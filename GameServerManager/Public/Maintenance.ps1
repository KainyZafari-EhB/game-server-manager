function Repair-GameServer {
    <#
    .SYNOPSIS
        Creates a server's container again from its game profile and server record, keeping
        the world data (the Docker volume).
    .DESCRIPTION
        For a server whose container is gone (status Missing), or whose container was made by an
        older version of this tool (for example a Minecraft server without a fixed version, or an
        Unturned server that still updates itself on every start). A running server is stopped
        first; a server that should be running is started again afterwards.
        The image is pulled again, so a newer image may be used; the game version stays the same.
    .PARAMETER GameVersion
        Minecraft servers without a fixed version: the version to fix. Without it, the version is
        read from the server's log (the version it ran last).
    .EXAMPLE
        Repair-GameServer -Name survival
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [string]$GameVersion
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GameProfile -Id $rec.Game
        $gsmHost = Get-GsmHost -Name $rec.Host
        $log = @{ HostName = $rec.Host; Server = $Name; Action = 'RepairServer' }

        $version = $rec.GameVersion
        if ((Get-GsmVersionMethod -GameProfile $gameProfile) -eq 'Env') {
            if ($GameVersion) { $version = Resolve-GsmGameVersion -GameProfile $gameProfile -Requested $GameVersion }
            elseif (-not $version) {
                # Server from before versions were fixed: keep the version it already runs.
                $pattern = $gameProfile.Version['LogPattern']
                if ($pattern) {
                    try { $version = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.LogMatch -ArgumentList $rec.Container, $pattern }
                    catch { Write-Debug $_ }
                }
                if (-not (Test-GsmGameVersionValue "$version")) {
                    throw "De versie van '$Name' is niet bekend (geen container of geen versie in de log). Geef ze op met -GameVersion, bv. -GameVersion 1.21.4."
                }
            }
        }
        elseif ($GameVersion) {
            $null = Resolve-GsmGameVersion -GameProfile $gameProfile -Requested $GameVersion   # throws with the reason
        }

        $versionText = if ($version) { " (versie $version)" } else { '' }
        if (-not $PSCmdlet.ShouldProcess($Name, "Container opnieuw aanmaken$versionText; de wereld blijft behouden")) { return }

        $shouldRun = $rec.DesiredState -eq 'Running'
        $status = (Get-GameServer -Name $Name).Status
        if ($status -in 'Running', 'Recovered') { Invoke-GsmServerAction -Name $Name -Action Stop -ErrorAction Stop }

        $rec = Update-GsmServerRecord -Name $Name -Change { param($x) Set-GsmRecordField -Record $x -Name GameVersion -Value $version }
        try {
            $containerId = Reset-GsmContainer -Record $rec -GameProfile $gameProfile
        }
        catch {
            Write-GsmLog -Level ERROR -Message "Container van '$Name' opnieuw aanmaken mislukt: $($_.Exception.Message)" @log -Result 'Failed'
            throw
        }
        $null = Update-GsmServerRecord -Name $Name -Change { param($x) Set-GsmRecordField -Record $x -Name ContainerId -Value $containerId }
        Write-GsmLog -Message "Container van '$Name' opnieuw aangemaakt$versionText" @log -Result 'Success'

        if ($shouldRun) { Invoke-GsmServerAction -Name $Name -Action Start -ErrorAction Stop }
        Get-GameServer -Name $Name
    }
}

function Update-GameServer {
    <#
    .SYNOPSIS
        Updates a game server to a newer game version, with a backup first and a rollback when
        the updated server does not start.
    .DESCRIPTION
        1. Backup of the world ("pre-update").
        2. Minecraft: container again with the new version. Unturned: the game updates itself
           through Steam on the next start.
        3. Start and wait for the ready line.
        4. Not ready? The world from step 1 comes back (Minecraft also on the old version) and
           the error says what happened. Unturned cannot go back to the old game version (Steam
           only offers the newest), so there only the world comes back.
        A server that was stopped is stopped again afterwards.
    .PARAMETER Version
        Minecraft: the version to update to. Default: the newest release.
    .EXAMPLE
        Update-GameServer -Name survival
    .EXAMPLE
        Update-GameServer -Name survival -Version 1.21.5
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [string]$Version
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GameProfile -Id $rec.Game
        $method = Get-GsmVersionMethod -GameProfile $gameProfile
        if (-not $method) { throw "Game '$($rec.Game)' ondersteunt geen updates via deze tool." }
        $log = @{ HostName = $rec.Host; Server = $Name; Action = 'UpdateServer' }

        $oldVersion = $rec.GameVersion
        $newVersion = Resolve-GsmGameVersion -GameProfile $gameProfile -Requested $Version
        if ($method -eq 'Env' -and $oldVersion -and $newVersion -eq $oldVersion) {
            Write-GsmLog -Message "'$Name' draait al versie $newVersion; geen update nodig" @log -Result 'UpToDate'
            return Get-GameServer -Name $Name
        }
        $what = if ($method -eq 'Env') { "Bijwerken van $(if ($oldVersion) { $oldVersion } else { 'onbekende versie' }) naar $newVersion" } else { 'Bijwerken naar de nieuwste versie' }
        if (-not $PSCmdlet.ShouldProcess($Name, "$what (eerst een back-up)")) { return }

        $wasRunning = $rec.DesiredState -eq 'Running'
        $backup = $null
        try { $backup = Backup-GameServer -Name $Name -Label 'pre-update' -NoPrune -Confirm:$false }
        catch {
            if ($_.Exception.Message -notlike '*Geen data gevonden*') { throw "Update afgebroken: back-up vooraf mislukt. $($_.Exception.Message)" }
        }

        Invoke-GsmServerAction -Name $Name -Action Stop -ErrorAction Stop
        if ($method -eq 'Env') {
            $rec = Update-GsmServerRecord -Name $Name -Change { param($x) Set-GsmRecordField -Record $x -Name GameVersion -Value $newVersion }
            $null = Reset-GsmContainer -Record $rec -GameProfile $gameProfile
        }
        else {
            Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.TouchFile `
                -ArgumentList $rec.Volume, $gameProfile.Version.Path, (Get-GsmSetting).Backup.HelperImage | Out-Null
        }
        Write-GsmLog -Message "${what}: server wordt gestart en gecontroleerd" @log -Result 'Started'
        Invoke-GsmServerAction -Name $Name -Action Start -ErrorAction Stop

        if (Wait-GsmServerHealthy -Record $rec -GameProfile $gameProfile -TimeoutSeconds (Get-GsmStartupTimeout -GameProfile $gameProfile)) {
            Write-GsmLog -Message "Update van '$Name' gelukt$(if ($newVersion) { " (versie $newVersion)" })" @log -Result 'Success'
            if (-not $wasRunning) { Invoke-GsmServerAction -Name $Name -Action Stop -ErrorAction Stop }
            return Get-GameServer -Name $Name
        }

        # Rollback
        Write-GsmLog -Level ERROR -Message "Server '$Name' werd niet klaar na de update; terugzetten" @log -Result 'Failed'
        Invoke-GsmServerAction -Name $Name -Action Stop -ErrorAction Stop
        if ($method -eq 'Env') {
            $rec = Update-GsmServerRecord -Name $Name -Change { param($x) Set-GsmRecordField -Record $x -Name GameVersion -Value $oldVersion }
            $null = Reset-GsmContainer -Record $rec -GameProfile $gameProfile
        }
        if ($backup) { Restore-GameServer -Name $Name -Backup $backup.Name -NoSafetyBackup -Confirm:$false | Out-Null }
        if ($wasRunning) { Invoke-GsmServerAction -Name $Name -Action Start -ErrorAction Continue }
        $back = if ($method -eq 'Env') { "versie $(if ($oldVersion) { $oldVersion } else { 'van voor de update' }) en de wereld van voor de update" } else { 'de wereld van voor de update (de game zelf blijft op de nieuwe versie)' }
        Write-GsmLog -Level WARNING -Message "Update van '$Name' teruggedraaid naar $back" @log -Result 'RolledBack'
        throw "Update van '$Name' mislukt: de server werd niet klaar. Teruggezet naar $back."
    }
}
