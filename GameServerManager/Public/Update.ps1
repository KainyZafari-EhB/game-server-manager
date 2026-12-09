function Update-GameServer {
    <#
    .SYNOPSIS
        Updates a server to the newest version of its Docker image, and goes back to the previous
        version (image and world) when the new one does not start.
    .DESCRIPTION
        1. Pull the image (after step 2). Nothing new: nothing changes (unless -Force).
        2. Keep the current image as gsm-image/<server>:previous, so it stays on the host.
        3. Stop the server and make a back-up of the world (label pre-update).
        4. Recreate the container with the new image and start it.
        5. Wait until the ready line appears (-TimeoutSeconds, default the game's start-up time).
        If the new version crashes or is not ready in time, the container is recreated with the
        kept image, the pre-update back-up is restored (a new version may have converted the
        world) and the server is started again. A server that was stopped is started for the check
        and stopped again afterwards. Both outcomes are logged and sent to Discord when that is on.
        Unturned downloads its game files when it starts, so its update only renews the image
        around it; a rollback restores the world, not an older game version.
    .EXAMPLE
        Update-GameServer survival
    .EXAMPLE
        Get-GameServer | Update-GameServer -Confirm:$false
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Name,
        # Recreate and check the server even when the image did not change.
        [switch]$Force,
        [ValidateRange(10, 7200)][int]$TimeoutSeconds
    )
    process {
        foreach ($n in $Name) {
            $rec = Get-GsmServerRecord -Name $n
            if (-not $rec) { throw "Onbekende server '$n'." }
            $gameProfile = Get-GameProfile -Id $rec.Game
            $gsmHost = Get-GsmHost -Name $rec.Host
            $log = @{ HostName = $rec.Host; Server = $n; Action = 'Update' }
            $image = $gameProfile.Image

            $oldId = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.ContainerImage -ArgumentList $rec.Container
            if (-not $oldId) { throw "De container van '$n' bestaat niet; een update kan pas als de server er is." }
            # Keep the version in use under a name of its own BEFORE pulling: the pull moves the
            # image's tag, and Docker may then delete the old version.
            $rollbackTag = Get-GsmImageTag -Name $n -Which previous
            Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.TagImage -ArgumentList $oldId, $rollbackTag | Out-Null
            $new = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.PullImage -ArgumentList $image
            $result = [ordered]@{ PSTypeName = 'Gsm.UpdateResult'; Name = $n; Image = $image; OldImageId = $oldId; NewImageId = $new.Id; Updated = $false; RolledBack = $false; Message = '' }
            if ($new.Id -eq $oldId -and -not $Force) {
                $result.Message = 'Al de nieuwste versie.'
                Write-GsmLog -Message "Server '$n' heeft al de nieuwste versie van $image" @log -Result 'UpToDate'
                [pscustomobject]$result
                continue
            }
            if (-not $PSCmdlet.ShouldProcess($n, "Bijwerken naar de nieuwste $image (server wordt herstart)")) { continue }

            $timeout = if ($TimeoutSeconds) { $TimeoutSeconds } elseif (Get-GsmOptional $gameProfile 'StartupTimeoutSeconds') { [int]$gameProfile.StartupTimeoutSeconds } else { [int](Get-GsmSetting).StartupTimeoutSeconds }

            $wasRunning = (Get-GameServer -Name $n).Status -in 'Running', 'Recovered'
            if ($wasRunning) { Invoke-GsmServerAction -Name $n -Action Stop -ErrorAction Stop }
            $backup = $null
            try { $backup = Backup-GameServer -Name $n -Label 'pre-update' -NoPrune -Confirm:$false }
            catch {
                if ($_.Exception.Message -notlike '*Geen data gevonden*') {
                    if ($wasRunning) { Invoke-GsmServerAction -Name $n -Action Start -ErrorAction Continue }
                    throw "Update van '$n' afgebroken: back-up vooraf mislukt. $($_.Exception.Message)"
                }
            }

            Write-GsmLog -Message "Server '$n' wordt bijgewerkt ($($oldId.Substring(0, [math]::Min(19, $oldId.Length))) -> $($new.Id.Substring(0, [math]::Min(19, $new.Id.Length))))" @log -Result 'Started'
            $ok = $false
            $why = ''
            try {
                Reset-GsmServerContainer -Record $rec -GameProfile $gameProfile -Image $image -NoPull
                Invoke-GsmServerAction -Name $n -Action Start -ErrorAction Stop
                $ok = Wait-GsmServerHealthy -Record $rec -GameProfile $gameProfile -TimeoutSeconds $timeout
                if (-not $ok) { $why = "niet klaar binnen $timeout s of gecrasht" }
            }
            catch { $why = $_.Exception.Message }

            if ($ok) {
                $rec = Get-GsmServerRecord -Name $n
                $rec.Image = $image
                $rec.LastUpdate = [ordered]@{ At = (Get-Date).ToString('o'); From = $oldId; To = $new.Id; Result = 'Success' }
                Save-GsmServerRecord -Record $rec
                if (-not $wasRunning) { Invoke-GsmServerAction -Name $n -Action Stop -ErrorAction Continue }
                $result.Updated = $true
                $result.Message = 'Bijgewerkt en klaar.'
                Write-GsmLog -Message "Server '$n' is bijgewerkt naar de nieuwste $image en is klaar" @log -Result 'Success'
                [pscustomobject]$result
                continue
            }

            # Roll back: previous image, world from before the update.
            Write-GsmLog -Level WARNING -Message "Nieuwe versie van '$n' werkt niet ($why); terugzetten" @log -Result 'Failed'
            try {
                Invoke-GsmServerAction -Name $n -Action Stop -ErrorAction SilentlyContinue
                Reset-GsmServerContainer -Record $rec -GameProfile $gameProfile -Image $rollbackTag -NoPull
                if ($backup) { Restore-GameServer -Name $n -Backup $backup.Name -NoSafetyBackup -Confirm:$false | Out-Null }
                if ($wasRunning) { Invoke-GsmServerAction -Name $n -Action Start -ErrorAction Stop }
            }
            catch {
                Write-GsmLog -Level ERROR -Message "Terugzetten van '$n' mislukt: $($_.Exception.Message)" @log -Result 'RollbackFailed'
                throw "Update van '$n' mislukt ($why) en terugzetten ook: $($_.Exception.Message)"
            }
            $rec = Get-GsmServerRecord -Name $n
            $rec.LastUpdate = [ordered]@{ At = (Get-Date).ToString('o'); From = $oldId; To = $new.Id; Result = 'RolledBack'; Error = $why }
            Save-GsmServerRecord -Record $rec
            Write-GsmLog -Level ERROR -Message "Update van '$n' mislukt ($why); vorige versie en wereld teruggezet" @log -Result 'RolledBack'
            throw "Update van '$n' mislukt ($why). De vorige versie en de wereld van voor de update zijn teruggezet."
        }
    }
}
