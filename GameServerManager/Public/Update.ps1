function Test-GameServerUpdate {
    <#
    .SYNOPSIS
        Checks whether a newer version of a game server is available, and says so (once per new
        version) in the log, on the web page and in Discord.
    .DESCRIPTION
        Two things are checked:
        - the Docker image: is the image the container uses still the one Docker Hub has for the
          profile's tag (images from other registries are not checked);
        - for Steam games (profile key Steam, e.g. Unturned): the build that is installed against
          the newest public build, and whether the last update when starting failed.
        The monitor runs this by itself each time a server has started and is ready
        (setting UpdateCheck.OnStart). The result is kept with the server (Get-GameServer shows
        UpdateAvailable). Install the update with Update-GameServer.
    .EXAMPLE
        Test-GameServerUpdate survival
    .EXAMPLE
        Get-GameServer | Test-GameServerUpdate | Where-Object UpdateAvailable
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Name)
    process {
        foreach ($n in $Name) {
            $rec = Get-GsmServerRecord -Name $n
            if (-not $rec) { throw "Onbekende server '$n'." }
            $gameProfile = Get-GameProfile -Id $rec.Game
            $gsmHost = Get-GsmHost -Name $rec.Host

            $image = [ordered]@{ Current = $null; Latest = $null; Available = $false; Error = $null }
            try {
                $digests = @(Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.ImageDigests -ArgumentList $rec.Container)
                if ($digests) { $image.Current = "$($digests[0])" }
                $remote = Get-GsmRemoteImageDigest -Image $gameProfile.Image
                if ($remote) {
                    $image.Latest = $remote
                    $image.Available = [bool]($digests -and -not (Test-GsmImageCurrent -Digests $digests -Remote $remote))
                }
            }
            catch { $image.Error = $_.Exception.Message }

            $game = $null
            $steam = Get-GsmOptional $gameProfile 'Steam'
            if ($steam) {
                $game = [ordered]@{ Installed = $null; Latest = $null; Available = $false; Failed = $false; Error = $null }
                try {
                    $m = Get-GsmSteamBuild -Record $rec -GameProfile $gameProfile
                    if ($m) {
                        $game.Installed = $m.BuildId
                        $game.Latest = $m.TargetBuildId
                        $game.Failed = -not $m.Complete
                    }
                    # The newest build according to Steam itself (needs the container running).
                    $latest = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.SteamLatestBuild `
                        -ArgumentList $rec.Container, ([string]$steam.SteamCmd), ([string](Get-GsmOptional $steam 'User')), ([string]$steam.AppId)
                    if ($latest) { $game.Latest = "$latest" }
                    $game.Available = [bool]($game.Installed -and $game.Latest -and $game.Installed -ne $game.Latest)
                }
                catch { $game.Error = $_.Exception.Message }
            }

            $available = [bool]($image.Available -or ($game -and ($game.Available -or $game.Failed)))
            $previous = Get-GsmOptional $rec 'UpdateCheck'
            $notified = if ($previous) { Get-GsmOptional $previous 'NotifiedKey' } else { $null }
            $check = [ordered]@{ At = (Get-Date).ToString('o'); Available = $available; Image = $image; Game = $game; NotifiedKey = $notified }
            $message = Get-GsmUpdateMessage -Name $n -Check ([pscustomobject]@{ Image = [pscustomobject]$image; Game = $(if ($game) { [pscustomobject]$game }) }) -Image $gameProfile.Image

            # Say it once per new version, not at every start.
            $key = "$($image.Latest)|$(if ($game) { $game.Latest })"
            if ($available -and $key -ne $notified) {
                Write-GsmLog -Level WARNING -Message $message -HostName $rec.Host -Server $n -Action 'Update' -Result 'Available'
                $check.NotifiedKey = $key
            }
            $rec | Add-Member -NotePropertyName UpdateCheck -NotePropertyValue $check -Force
            Save-GsmServerRecord -Record $rec

            [pscustomobject]@{
                PSTypeName      = 'Gsm.UpdateCheck'
                Name            = $n
                UpdateAvailable = $available
                ImageUpdate     = $image.Available
                GameUpdate      = [bool]($game -and ($game.Available -or $game.Failed))
                InstalledBuild  = if ($game) { $game.Installed } else { $null }
                LatestBuild     = if ($game) { $game.Latest } else { $null }
                Message         = $message
                Error           = (@($image.Error, $(if ($game) { $game.Error })) | Where-Object { $_ }) -join '; '
            }
        }
    }
}

function Update-GameServer {
    <#
    .SYNOPSIS
        Updates a game server to the newest version and restarts it, also when it is running,
        so the update really takes effect.
    .DESCRIPTION
        1. Pull the newest image; the image in use is kept as gsm-image/<server>:previous.
        2. Stop the server (players are disconnected) and back up the world (label pre-update).
        3. New image: recreate the container with it. Steam games (Unturned): put the manifest of
           the old build aside, so SteamCMD gets the newest build when the server starts (Steam
           refuses the old manifest to anonymous logins, and the update would fail).
        4. Start it and wait until it is ready (-TimeoutSeconds, default the game's start-up time).
        5. Steam games: check that the newest build is really installed.
        A new image that does not start is rolled back: previous image and the world from before
        the update. A server that was stopped is started for the update and stopped again.
        Games that fetch their newest version themselves when they start (Minecraft) get it in
        step 4 too. Every outcome is logged and sent to Discord when that is on.
    .EXAMPLE
        Update-GameServer survival
    .EXAMPLE
        Get-GameServer | Where-Object UpdateAvailable | Update-GameServer -Confirm:$false
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Name,
        # Recreate the container even when the image did not change.
        [switch]$Force,
        [ValidateRange(10, 7200)][int]$TimeoutSeconds
    )
    process {
        foreach ($n in $Name) {
            $rec = Get-GsmServerRecord -Name $n
            if (-not $rec) { throw "Onbekende server '$n'." }
            $gameProfile = Get-GameProfile -Id $rec.Game
            $gsmHost = Get-GsmHost -Name $rec.Host
            $settings = Get-GsmSetting
            $log = @{ HostName = $rec.Host; Server = $n; Action = 'Update' }
            $image = $gameProfile.Image
            $steam = Get-GsmOptional $gameProfile 'Steam'

            $oldId = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.ContainerImage -ArgumentList $rec.Container
            if (-not $oldId) { throw "De container van '$n' bestaat niet; een update kan pas als de server er is." }
            if (-not $PSCmdlet.ShouldProcess($n, "Bijwerken naar de nieuwste versie en herstarten")) { continue }

            # Keep the version in use under a name of its own BEFORE pulling: the pull moves the
            # image's tag, and Docker may then delete the old version.
            $rollbackTag = Get-GsmImageTag -Name $n -Which previous
            Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.TagImage -ArgumentList $oldId, $rollbackTag | Out-Null
            $new = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.PullImage -ArgumentList $image
            $newImage = ($new.Id -ne $oldId) -or $Force
            $before = if ($steam) { Get-GsmSteamBuild -Record $rec -GameProfile $gameProfile } else { $null }

            $result = [ordered]@{ PSTypeName = 'Gsm.UpdateResult'; Name = $n; Image = $image; OldImageId = $oldId; NewImageId = $new.Id
                NewImage = [bool]$newImage; OldBuild = $(if ($before) { $before.BuildId }); NewBuild = $null; Updated = $false; RolledBack = $false; Message = '' }
            $timeout = if ($TimeoutSeconds) { $TimeoutSeconds } elseif (Get-GsmOptional $gameProfile 'StartupTimeoutSeconds') { [int]$gameProfile.StartupTimeoutSeconds } else { [int]$settings.StartupTimeoutSeconds }

            $wasRunning = (Get-GameServer -Name $n).Status -in 'Running', 'Recovered', 'Unresponsive'
            if ($wasRunning) { Invoke-GsmServerAction -Name $n -Action Stop -ErrorAction Stop }
            $backup = $null
            try { $backup = Backup-GameServer -Name $n -Label 'pre-update' -NoPrune -Confirm:$false }
            catch {
                if ($_.Exception.Message -notlike '*Geen data gevonden*') {
                    if ($wasRunning) { Invoke-GsmServerAction -Name $n -Action Start -ErrorAction Continue }
                    throw "Update van '$n' afgebroken: back-up vooraf mislukt. $($_.Exception.Message)"
                }
            }

            $what = if ($newImage) { "nieuwe image $image" } else { "herstart, image $image was al de nieuwste" }
            Write-GsmLog -Message "Server '$n' wordt bijgewerkt ($what)" @log -Result 'Started'
            $ok = $false
            $why = ''
            try {
                if ($newImage) { Reset-GsmServerContainer -Record $rec -GameProfile $gameProfile -Image $image -NoPull }
                if ($steam) {
                    Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.SteamPrepareUpdate `
                        -ArgumentList $rec.Volume, ([string]$steam.AppId), $settings.Backup.HelperImage | Out-Null
                }
                Invoke-GsmServerAction -Name $n -Action Start -ErrorAction Stop
                $ok = Wait-GsmServerHealthy -Record (Get-GsmServerRecord -Name $n) -GameProfile $gameProfile -TimeoutSeconds $timeout
                if (-not $ok) { $why = "niet klaar binnen $timeout s of gecrasht" }
            }
            catch { $why = $_.Exception.Message }

            if ($ok) {
                $gameError = $null
                if ($steam) {
                    $after = Get-GsmSteamBuild -Record $rec -GameProfile $gameProfile
                    if ($after) {
                        $result.NewBuild = $after.BuildId
                        if (-not $after.Complete -or ($after.TargetBuildId -and $after.BuildId -ne $after.TargetBuildId)) {
                            $gameError = "Steam kon de spelbestanden niet bijwerken (build $($after.BuildId), nieuwste $($after.TargetBuildId))"
                        }
                    }
                }
                $rec = Get-GsmServerRecord -Name $n
                $rec.Image = $image
                $rec.LastUpdate = [ordered]@{ At = (Get-Date).ToString('o'); From = $oldId; To = $new.Id; OldBuild = $result.OldBuild; NewBuild = $result.NewBuild
                    Result = $(if ($gameError) { 'GameFailed' } else { 'Success' }); Error = $gameError }
                # The check from before the update no longer holds.
                $rec | Add-Member -NotePropertyName UpdateCheck -NotePropertyValue $null -Force
                Save-GsmServerRecord -Record $rec
                if (-not $wasRunning) { Invoke-GsmServerAction -Name $n -Action Stop -ErrorAction Continue }
                if ($gameError) {
                    Write-GsmLog -Level ERROR -Message "Update van '$n': $gameError. De server draait met de vorige spelversie." @log -Result 'Failed'
                    throw "Update van '$n' niet volledig: $gameError. De server draait met de vorige spelversie."
                }
                $parts = @()
                if ($newImage) { $parts += 'nieuwe image' }
                if ($steam -and $result.NewBuild) {
                    $parts += if ($result.OldBuild -and $result.OldBuild -ne $result.NewBuild) { "spelversie build $($result.OldBuild) -> $($result.NewBuild)" } else { "spelversie al de nieuwste (build $($result.NewBuild))" }
                }
                $result.Updated = [bool]($newImage -or ($steam -and $result.OldBuild -ne $result.NewBuild))
                $result.Message = "Bijgewerkt en herstart$(if ($parts) { ': ' + ($parts -join ', ') }). De server is klaar."
                Write-GsmLog -Message "Server '$n': $($result.Message)" @log -Result 'Success'
                [pscustomobject]$result
                continue
            }

            if (-not $newImage) {
                # Same image: there is no older version to go back to. The world is in the back-up.
                $rec = Get-GsmServerRecord -Name $n
                $rec.LastUpdate = [ordered]@{ At = (Get-Date).ToString('o'); From = $oldId; To = $new.Id; Result = 'Failed'; Error = $why }
                Save-GsmServerRecord -Record $rec
                $hint = if ($backup) { " De wereld van voor de update staat in back-up '$($backup.Name)'." } else { '' }
                Write-GsmLog -Level ERROR -Message "Update van '$n' mislukt: $why.$hint" @log -Result 'Failed'
                throw "Update van '$n' mislukt: $why.$hint"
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
