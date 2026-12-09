function Set-GameServerMemory {
    <#
    .SYNOPSIS
        Sets the most memory a server may use. The server takes what it needs, up to this limit.
    .DESCRIPTION
        The limit is a hard Docker memory limit: the server can never use more, so it cannot take
        all of the computer's memory.
        - Most games (Unturned, Factorio) only use what they need; the new limit applies at once,
          also while the server runs.
        - Java games (Minecraft, profile key JavaHeap) start with a small heap that grows when
          needed, up to what fits under the limit, and give memory back when it is quiet. The heap
          size is fixed when Java starts, so the container is made again (same image, the world is
          kept). A running server is stopped and started for that: pass -Restart.
        The limit must be at least the game's minimum and leave 1 GB for the computer itself.
    .EXAMPLE
        Set-GameServerMemory survival -MaxGB 4 -Restart
    .EXAMPLE
        Set-GameServerMemory vrienden -MaxGB 3
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, Position = 1)][ValidateRange(1, 256)][int]$MaxGB,
        [switch]$Restart
    )
    $rec = Get-GsmServerRecord -Name $Name
    if (-not $rec) { throw "Onbekende server '$Name'." }
    $gameProfile = Get-GameProfile -Id $rec.Game
    $min = [int]$gameProfile.MinResources.MemoryGB
    if ($MaxGB -lt $min) { throw "$($gameProfile.DisplayName) heeft minstens $min GB nodig." }
    $gsmHost = Get-GsmHost -Name $rec.Host
    $total = try { [double](Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Resources).TotalMemoryGB } catch { 0 }
    if ($total -gt 0 -and $MaxGB -gt [math]::Floor($total) - 1) {
        throw "Host '$($rec.Host)' heeft $total GB geheugen: kies hooguit $([math]::Floor($total) - 1) GB, zodat de computer zelf genoeg overhoudt."
    }

    # Java reads its heap size only when it starts: then the container is made again.
    $recreate = [bool]((Get-GsmOptional $gameProfile 'JavaHeap') -or (Get-GsmOptional $gameProfile 'MemoryEnv'))
    $status = (Get-GameServer -Name $Name).Status
    $running = $status -in 'Running', 'Recovered', 'Unresponsive', 'Starting', 'NotReady'
    if ($recreate -and $running -and -not $Restart) {
        throw "Server '$Name' draait. $($gameProfile.DisplayName) leest het geheugen alleen bij het starten: gebruik -Restart (de server is dan even weg)."
    }
    $what = if ($recreate -and $running) { "Maximaal geheugen op $MaxGB GB zetten en herstarten" } else { "Maximaal geheugen op $MaxGB GB zetten" }
    if (-not $PSCmdlet.ShouldProcess($Name, $what)) { return }

    $log = @{ HostName = $rec.Host; Server = $Name; Action = 'Memory' }
    $old = $rec.MemoryGB
    $rec.MemoryGB = $MaxGB
    Save-GsmServerRecord -Record $rec
    $restarted = $false
    try {
        if ($recreate) {
            if ($running) { Stop-GameServer -Name $Name | Out-Null }
            # Exactly the image the container uses now: the game version does not change.
            $image = @(Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.ImageDigests -ArgumentList $rec.Container)[0]
            if (-not $image) { $image = $gameProfile.Image }
            Reset-GsmServerContainer -Record $rec -GameProfile $gameProfile -Image "$image" -NoPull
            if ($running) {
                Start-GameServer -Name $Name | Out-Null
                $restarted = $true
                $timeout = if ($gameProfile.PSObject.Properties['StartupTimeoutSeconds']) { $gameProfile.StartupTimeoutSeconds } else { (Get-GsmSetting).StartupTimeoutSeconds }
                $fresh = Get-GsmServerRecord -Name $Name
                if (-not (Wait-GsmServerHealthy -Record $fresh -GameProfile $gameProfile -TimeoutSeconds $timeout)) {
                    throw "de server start niet goed op met $MaxGB GB. Kijk bij de console wat er misgaat, of kies meer geheugen."
                }
            }
        }
        else {
            Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.SetMemoryLimit -ArgumentList $rec.Container, ($MaxGB * 1024) | Out-Null
        }
    }
    catch {
        Write-GsmLog -Level ERROR -Message "Maximaal geheugen van '$Name' op $MaxGB GB zetten mislukt: $($_.Exception.Message)" @log -Result 'Failed'
        throw "Maximaal geheugen van '$Name' op $MaxGB GB zetten mislukt: $($_.Exception.Message)"
    }
    Write-GsmLog -Message "Maximaal geheugen van '$Name': $old GB -> $MaxGB GB" @log -Result 'Success'
    $how = if ($restarted) { ' De server is herstart en klaar.' } elseif ($recreate) { ' Wordt gebruikt bij de volgende start.' } else { ' Meteen actief, zonder herstart.' }
    [pscustomobject]@{
        PSTypeName = 'Gsm.MemoryResult'
        Name       = $Name
        MaxGB      = $MaxGB
        Restarted  = $restarted
        Message    = "Server '$Name' mag nu hooguit $MaxGB GB geheugen gebruiken en neemt alleen wat hij nodig heeft.$how"
    }
}
