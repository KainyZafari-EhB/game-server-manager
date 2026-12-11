function Backup-GameServer {
    <#
    .SYNOPSIS
        Backs up a server's world and config to the backup volume on its host.
    .DESCRIPTION
        If the server runs and the game supports it, saving is paused during the backup
        (Minecraft: save-off, save-all flush ... save-on) so the files are consistent.
        Games that cannot pause saving (Unturned) save first and the backup waits until the
        game confirms the save, so it holds the current world.
        Afterwards, the oldest backups beyond the server's retention are deleted.
    .PARAMETER Label
        Short tag in the file name, e.g. manual, scheduled, pre-restore.
    .PARAMETER NoPrune
        Skip the retention cleanup (used for the safety backup before a restore).
    .EXAMPLE
        Backup-GameServer -Name survival
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)][string[]]$Name,
        [ValidatePattern('^[a-z0-9][a-z0-9-]{0,19}$')][string]$Label = 'manual',
        [switch]$NoPrune
    )
    process {
        foreach ($n in $Name) {
            $rec = Get-GsmServerRecord -Name $n
            if (-not $rec) { throw "Onbekende server '$n'." }
            if (-not $PSCmdlet.ShouldProcess($n, 'Back-up maken')) { continue }

            $gameProfile = Get-GameProfile -Id $rec.Game
            $gsmHost = Get-GsmHost -Name $rec.Host
            $cfg = (Get-GsmSetting).Backup
            $file = Get-GsmBackupFileName -Server $n -Label $Label
            $log = @{ HostName = $rec.Host; Server = $n; Action = 'Backup' }

            # Pause world saving so the files don't change during tar.
            $saveOff = Get-GsmProfileCommand -GameProfile $gameProfile -Key 'SaveOff'
            $paused = $false
            if ($saveOff) {
                try {
                    foreach ($cmd in $saveOff, (Get-GsmProfileCommand -GameProfile $gameProfile -Key 'Save')) {
                        if ($cmd) { Invoke-GsmConsoleCommand -Record $rec -GameProfile $gameProfile -Command $cmd | Out-Null }
                    }
                    $paused = $true
                }
                catch {
                    Write-GsmLog -Level DEBUG -Message "Saves niet gepauzeerd (server draait waarschijnlijk niet): $($_.Exception.Message)" @log -Result 'Skipped'
                }
            }
            elseif ($gameProfile.PSObject.Properties['SaveConfirmPattern'] -and $gameProfile.SaveConfirmPattern -and
                    (Get-GsmProfileCommand -GameProfile $gameProfile -Key 'Save')) {
                # Games that cannot pause saving (Unturned): save first and wait for the game to
                # confirm, so the backup holds the current world instead of the last autosave.
                try {
                    if (-not (Invoke-GsmConfirmedSave -Record $rec -GameProfile $gameProfile)) {
                        Write-GsmLog -Level WARNING -Message "Geen bevestiging van de save voor '$n'; back-up bevat mogelijk de vorige save" @log -Result 'Unconfirmed'
                    }
                }
                catch {
                    Write-GsmLog -Level DEBUG -Message "Niet eerst opgeslagen (server draait waarschijnlijk niet): $($_.Exception.Message)" @log -Result 'Skipped'
                }
            }

            try {
                $size = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.BackupCreate `
                    -ArgumentList $rec.Volume, $cfg.Volume, $n, $file, (Get-GsmBackupPath -GameProfile $gameProfile), $cfg.HelperImage
            }
            catch {
                $err = $_.Exception.Message
                $null = Update-GsmServerRecord -Name $n -Property @{ LastBackup = [ordered]@{ At = (Get-Date).ToString('o'); File = $file; SizeBytes = 0; Result = 'Failed'; Error = $err } }
                Write-GsmLog -Level ERROR -Message "Back-up van '$n' mislukt: $err" @log -Result 'Failed'
                throw "Back-up van '$n' mislukt: $err"
            }
            finally {
                if ($paused) {
                    $saveOn = Get-GsmProfileCommand -GameProfile $gameProfile -Key 'SaveOn'
                    try { Invoke-GsmConsoleCommand -Record $rec -GameProfile $gameProfile -Command $saveOn | Out-Null }
                    catch { Write-GsmLog -Level WARNING -Message "Saves terug aanzetten mislukt voor '$n': $($_.Exception.Message)" @log -Result 'Failed' }
                }
            }

            $null = Update-GsmServerRecord -Name $n -Property @{ LastBackup = [ordered]@{ At = (Get-Date).ToString('o'); File = $file; SizeBytes = $size; Result = 'Success'; Error = $null } }
            Write-GsmLog -Message "Back-up '$file' gemaakt ($([math]::Round($size / 1MB, 1)) MB)" @log -Result 'Success'

            if (-not $NoPrune) {
                $old = Select-GsmBackupToPrune -Backups (Get-GameServerBackup -Name $n) -Retention $rec.Backup.Retention
                if ($old) {
                    try {
                        Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.BackupDelete `
                            -ArgumentList $cfg.Volume, $n, ([string[]]@($old.Name)), $false, $cfg.HelperImage | Out-Null
                        Write-GsmLog -Message "$(@($old).Count) oude back-up(s) verwijderd (retentie $($rec.Backup.Retention))" -HostName $rec.Host -Server $n -Action 'PruneBackups' -Result 'Success'
                    }
                    catch {
                        Write-GsmLog -Level WARNING -Message "Oude back-ups opruimen mislukt: $($_.Exception.Message)" -HostName $rec.Host -Server $n -Action 'PruneBackups' -Result 'Failed'
                    }
                }
            }

            # A copy on another host, if the server has one set (only regular back-ups, not the
            # safety ones before a restore or update). A failed copy does not undo the back-up.
            $copyTo = Get-GsmOptional $rec.Backup 'CopyToHost'
            if ($copyTo -and -not $NoPrune) {
                try { Copy-GameServerBackup -Name $n -Backup $file -DestinationHost $copyTo -Confirm:$false | Out-Null }
                catch { Write-Debug "Kopie mislukt (al gelogd): $($_.Exception.Message)" }
            }

            Get-GameServerBackup -Name $n | Where-Object Name -eq $file
        }
    }
}

function Copy-GameServerBackup {
    <#
    .SYNOPSIS
        Copies a back-up of a server to another host, so the world survives when the server's
        own computer breaks.
    .DESCRIPTION
        The file travels in chunks through this computer (the hosts do not need to reach each
        other, only Docker) and is checked with SHA-256 on arrival; a damaged copy is deleted.
        Without -Backup the newest back-up is copied. On the destination, back-ups beyond the
        server's retention are cleaned up. Automatic: Set-GameServerBackup -CopyToHost.
    .EXAMPLE
        Copy-GameServerBackup survival -DestinationHost pc-jan
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [Parameter(Mandatory)][string]$DestinationHost,
        [string]$Backup
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $null = Get-GsmHost -Name $DestinationHost   # throws when unknown
        if ($DestinationHost -eq $rec.Host) { throw "Server '$Name' staat al op '$DestinationHost'; kies een andere host." }
        $all = @(Get-GameServerBackup -Name $Name)
        if (-not $Backup) {
            if (-not $all) { throw "Server '$Name' heeft nog geen back-ups." }
            $Backup = $all[0].Name
        }
        elseif ($Backup -notin @($all | ForEach-Object Name)) { throw "Back-up '$Backup' bestaat niet voor server '$Name'." }
        if (-not $PSCmdlet.ShouldProcess($Name, "Back-up '$Backup' kopiëren naar '$DestinationHost'")) { return }

        $log = @{ HostName = $rec.Host; Server = $Name; Action = 'CopyBackup' }
        try { $info = Copy-GsmBackupFile -Server $Name -FileName $Backup -FromHost $rec.Host -ToHost $DestinationHost }
        catch {
            Write-GsmLog -Level ERROR -Message "Back-up '$Backup' kopiëren naar '$DestinationHost' mislukt: $($_.Exception.Message)" @log -Result 'Failed'
            throw
        }
        Write-GsmLog -Message "Back-up '$Backup' gekopieerd naar '$DestinationHost' ($([math]::Round($info.SizeBytes / 1MB, 2)) MB, controlegetal klopt)" @log -Result 'Success'

        $cfg = (Get-GsmSetting).Backup
        $copies = @(Get-GameServerBackup -Name $Name -HostName $DestinationHost)
        $old = Select-GsmBackupToPrune -Backups $copies -Retention $rec.Backup.Retention
        if ($old) {
            try {
                Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $DestinationHost) -ScriptBlock $script:HostScript.BackupDelete `
                    -ArgumentList $cfg.Volume, $Name, ([string[]]@($old.Name)), $false, $cfg.HelperImage | Out-Null
            }
            catch { Write-GsmLog -Level WARNING -Message "Oude kopieën op '$DestinationHost' opruimen mislukt: $($_.Exception.Message)" @log -Result 'Failed' }
        }
        $copies | Where-Object Name -eq $Backup
    }
}

function Set-GameServerBackup {
    <#
    .SYNOPSIS
        Changes a server's back-up settings: how often, how many to keep, and whether every
        back-up is also copied to another host.
    .EXAMPLE
        Set-GameServerBackup survival -CopyToHost pc-jan
    .EXAMPLE
        Set-GameServerBackup survival -IntervalMinutes 120 -Retention 10 -CopyToHost ''
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [ValidateRange(0, 10080)][int]$IntervalMinutes,
        [ValidateRange(1, 100)][int]$Retention,
        # Another host that gets a copy of every back-up; '' turns it off.
        [AllowEmptyString()][string]$CopyToHost
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $b = [ordered]@{ IntervalMinutes = [int]$rec.Backup.IntervalMinutes; Retention = [int]$rec.Backup.Retention; CopyToHost = Get-GsmOptional $rec.Backup 'CopyToHost' }
        if ($PSBoundParameters.ContainsKey('IntervalMinutes')) { $b.IntervalMinutes = $IntervalMinutes }
        if ($PSBoundParameters.ContainsKey('Retention')) { $b.Retention = $Retention }
        if ($PSBoundParameters.ContainsKey('CopyToHost')) {
            if ($CopyToHost) {
                $null = Get-GsmHost -Name $CopyToHost
                if ($CopyToHost -eq $rec.Host) { throw "Een kopie op dezelfde host ('$CopyToHost') helpt niet als die computer stuk gaat; kies een andere host." }
            }
            $b.CopyToHost = if ($CopyToHost) { $CopyToHost } else { $null }
        }
        if (-not $PSCmdlet.ShouldProcess($Name, 'Back-up-instellingen aanpassen')) { return }
        $null = Update-GsmServerRecord -Name $Name -Property @{ Backup = $b }
        $copyText = if ($b.CopyToHost) { ", kopie naar '$($b.CopyToHost)'" } else { ', geen kopie' }
        Write-GsmLog -Message "Back-ups van '$Name': elke $($b.IntervalMinutes) min, $($b.Retention) bewaren$copyText" -HostName $rec.Host -Server $Name -Action 'SetBackup' -Result 'Success'
        [pscustomobject]$b
    }
}

function Get-GameServerBackup {
    <#
    .SYNOPSIS
        Lists a server's backups, newest first.
    .DESCRIPTION
        Without -HostName: the back-ups on the server's own host. With -HostName: the copies
        on another host (Copy-GameServerBackup, or Set-GameServerBackup -CopyToHost).
    .EXAMPLE
        Get-GameServerBackup survival
    .EXAMPLE
        Get-GameServerBackup survival -HostName pc-jan
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)][string]$Name,
        [string]$HostName
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $where = if ($HostName) { $HostName } else { $rec.Host }
        $cfg = (Get-GsmSetting).Backup
        $lines = Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $where) -ScriptBlock $script:HostScript.BackupList `
            -ArgumentList $cfg.Volume, $Name, $cfg.HelperImage
        ConvertFrom-GsmBackupListing -Server $Name -Lines @($lines) | ForEach-Object { $_ | Add-Member -NotePropertyName Host -NotePropertyValue $where -PassThru }
    }
}

function Restore-GameServer {
    <#
    .SYNOPSIS
        Restores a server's world and config from a chosen backup.
    .DESCRIPTION
        Stops the server if it runs, first makes a safety backup ("pre-restore") of the
        current state, replaces the data with the backup, and starts the server again
        if it was running.
        With -FromHost the back-up is a copy on another host (e.g. the server's own host lost
        its back-ups): it is copied back to the server's host first.
    .EXAMPLE
        Get-GameServerBackup survival
        Restore-GameServer -Name survival -Backup survival-20261116-120000-scheduled.tar.gz
    .EXAMPLE
        Restore-GameServer -Name survival -Backup survival-20261116-120000-scheduled.tar.gz -FromHost pc-jan
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Backup,
        [string]$FromHost,
        [switch]$NoSafetyBackup
    )

    $rec = Get-GsmServerRecord -Name $Name
    if (-not $rec) { throw "Onbekende server '$Name'." }
    if (-not (Test-GsmBackupFileName $Backup)) { throw "Ongeldige back-upnaam '$Backup'." }
    if ($FromHost -and $FromHost -ne $rec.Host) {
        if ($Backup -notin @(Get-GameServerBackup -Name $Name -HostName $FromHost | ForEach-Object Name)) {
            throw "Back-up '$Backup' bestaat niet op host '$FromHost'."
        }
        if (-not $PSCmdlet.ShouldProcess($Name, "Back-up '$Backup' van '$FromHost' terughalen naar '$($rec.Host)'")) { return }
        if ($Backup -notin @(Get-GameServerBackup -Name $Name | ForEach-Object Name)) {
            Copy-GsmBackupFile -Server $Name -FileName $Backup -FromHost $FromHost -ToHost $rec.Host | Out-Null
            Write-GsmLog -Message "Back-up '$Backup' teruggehaald van '$FromHost'" -HostName $rec.Host -Server $Name -Action 'CopyBackup' -Result 'Success'
        }
    }
    $available = @(Get-GameServerBackup -Name $Name)
    if ($Backup -notin @($available | ForEach-Object Name)) {
        throw "Back-up '$Backup' bestaat niet voor server '$Name'. Gebruik Get-GameServerBackup -Name $Name."
    }
    if (-not $PSCmdlet.ShouldProcess($Name, "Herstellen naar '$Backup' (huidige wereld wordt vervangen)")) { return }

    $log = @{ HostName = $rec.Host; Server = $Name; Action = 'Restore' }
    $wasRunning = (Get-GameServer -Name $Name).Status -in 'Running', 'Recovered'
    if ($wasRunning) { Invoke-GsmServerAction -Name $Name -Action Stop -ErrorAction Stop }

    if (-not $NoSafetyBackup) {
        try {
            $safety = Backup-GameServer -Name $Name -Label 'pre-restore' -NoPrune -Confirm:$false
            Write-GsmLog -Message "Veiligheidsback-up '$($safety.Name)' gemaakt voor de restore" @log -Result 'Success'
        }
        catch {
            if ($_.Exception.Message -notlike '*Geen data gevonden*') { throw "Restore afgebroken: veiligheidsback-up mislukt. $($_.Exception.Message)" }
        }
    }

    $gameProfile = Get-GameProfile -Id $rec.Game
    $cfg = (Get-GsmSetting).Backup
    try {
        Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.BackupRestore `
            -ArgumentList $rec.Volume, $cfg.Volume, $Name, $Backup, (Get-GsmBackupPath -GameProfile $gameProfile), $cfg.HelperImage | Out-Null
    }
    catch {
        Write-GsmLog -Level ERROR -Message "Restore van '$Name' naar '$Backup' mislukt: $($_.Exception.Message)" @log -Result 'Failed'
        throw
    }
    Write-GsmLog -Message "Server '$Name' hersteld naar '$Backup'" @log -Result 'Success'

    if ($wasRunning) { Invoke-GsmServerAction -Name $Name -Action Start -ErrorAction Stop }
    Get-GameServer -Name $Name
}
