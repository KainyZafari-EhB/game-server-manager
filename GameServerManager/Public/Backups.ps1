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
                $last = [ordered]@{ At = (Get-Date).ToString('o'); File = $file; SizeBytes = 0; Result = 'Failed'; Error = $err }
                $null = Update-GsmServerRecord -Name $n -Change { param($x) $x.LastBackup = $last }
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

            $last = [ordered]@{ At = (Get-Date).ToString('o'); File = $file; SizeBytes = $size; Result = 'Success'; Error = $null }
            $null = Update-GsmServerRecord -Name $n -Change { param($x) $x.LastBackup = $last }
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

            Get-GameServerBackup -Name $n | Where-Object Name -eq $file
        }
    }
}

function Get-GameServerBackup {
    <#
    .SYNOPSIS
        Lists a server's backups, newest first.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, ValueFromPipelineByPropertyName)][string]$Name)
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $cfg = (Get-GsmSetting).Backup
        $lines = Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.BackupList `
            -ArgumentList $cfg.Volume, $Name, $cfg.HelperImage
        ConvertFrom-GsmBackupListing -Server $Name -Lines @($lines)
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
    .EXAMPLE
        Get-GameServerBackup survival
        Restore-GameServer -Name survival -Backup survival-20261116-120000-scheduled.tar.gz
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Backup,
        [switch]$NoSafetyBackup
    )

    $rec = Get-GsmServerRecord -Name $Name
    if (-not $rec) { throw "Onbekende server '$Name'." }
    if (-not (Test-GsmBackupFileName $Backup)) { throw "Ongeldige back-upnaam '$Backup'." }
    $available = @(Get-GameServerBackup -Name $Name)
    if ($Backup -notin @($available | ForEach-Object Name)) {
        throw "Back-up '$Backup' bestaat niet voor server '$Name'. Gebruik Get-GameServerBackup -Name $Name."
    }
    if (-not $PSCmdlet.ShouldProcess($Name, "Herstellen naar '$Backup' (huidige wereld wordt vervangen)")) { return }

    $log = @{ HostName = $rec.Host; Server = $Name; Action = 'Restore' }
    $wasRunning = (Get-GameServer -Name $Name).Status -in 'Running', 'Recovered'
    if ($wasRunning) { Invoke-GsmServerAction -Name $Name -Action Stop -ErrorAction Stop }

    $safety = $null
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
        $err = $_.Exception.Message
        Write-GsmLog -Level ERROR -Message "Restore van '$Name' naar '$Backup' mislukt: $err" @log -Result 'Failed'
        # The data may be half replaced now: put the safety backup back.
        $back = 'De data kan onvolledig zijn; er was geen veiligheidsback-up om terug te zetten.'
        if ($safety) {
            try {
                Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.BackupRestore `
                    -ArgumentList $rec.Volume, $cfg.Volume, $Name, $safety.Name, (Get-GsmBackupPath -GameProfile $gameProfile), $cfg.HelperImage | Out-Null
                Write-GsmLog -Level WARNING -Message "Veiligheidsback-up '$($safety.Name)' teruggezet na de mislukte restore" @log -Result 'RolledBack'
                $back = "De wereld van voor de restore is teruggezet ($($safety.Name))."
                if ($wasRunning) { Invoke-GsmServerAction -Name $Name -Action Start -ErrorAction Continue }
            }
            catch {
                Write-GsmLog -Level ERROR -Message "Ook de veiligheidsback-up terugzetten mislukte: $($_.Exception.Message)" @log -Result 'Failed'
                $back = "Ook de veiligheidsback-up '$($safety.Name)' terugzetten mislukte; zet ze manueel terug met Restore-GameServer."
            }
        }
        throw "Restore van '$Name' naar '$Backup' mislukt: $err. $back"
    }
    Write-GsmLog -Message "Server '$Name' hersteld naar '$Backup'" @log -Result 'Success'

    if ($wasRunning) { Invoke-GsmServerAction -Name $Name -Action Start -ErrorAction Stop }
    Get-GameServer -Name $Name
}
