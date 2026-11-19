# Whitelist: who may join a server (Minecraft's alternative to a join password).
# Changes are console commands from the game profile (Whitelist section). When the server is not
# ready to take commands, they are queued in the server record (PendingCommands) and sent by the
# scheduler as soon as the server is ready.

function Get-GsmWhitelistProfile {
    param([Parameter(Mandatory)]$Record)
    $gameProfile = Get-GameProfile -Id $Record.Game
    if (-not $gameProfile.PSObject.Properties['Whitelist'] -or -not $gameProfile.Whitelist) {
        throw "Game '$($Record.Game)' heeft geen whitelist$(if ($gameProfile.PSObject.Properties['PasswordFile'] -and $gameProfile.PasswordFile) { ': gebruik een serverwachtwoord' })."
    }
    $gameProfile
}

function Test-GsmWhitelistPlayer {
    # Player names end up in a console command: only what the game allows in a name.
    param([Parameter(Mandatory)]$GameProfile, [Parameter(Mandatory)][string[]]$Player)
    foreach ($p in $Player) {
        if ($p -notmatch $GameProfile.Whitelist.PlayerPattern) { throw "Ongeldige spelersnaam '$p'." }
    }
}

function Send-GsmWhitelistCommand {
    <#
    .SYNOPSIS
        Sends whitelist commands now when the server is ready, otherwise queues them.
    .OUTPUTS
        'Applied' or 'Queued'. Throws when the game answers with an error (profile ErrorPattern).
    #>
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile, [Parameter(Mandatory)][string[]]$Command, [Parameter(Mandatory)][string]$What)
    $log = @{ HostName = $Record.Host; Server = $Record.Name; Action = 'Whitelist' }
    $healthy = $false
    try { $healthy = (Test-GameServerHealth -Name $Record.Name).Healthy } catch { Write-Debug $_ }
    if (-not $healthy) {
        $null = Update-GsmServerRecord -Name $Record.Name -Change { param($x) $x.PendingCommands = @(@($x.PendingCommands) | Where-Object { $_ }) + $Command }
        Write-GsmLog -Message "$What voor '$($Record.Name)': wordt toegepast zodra de server draait" @log -Result 'Queued'
        return 'Queued'
    }
    $errorPattern = $GameProfile.Whitelist['ErrorPattern']
    foreach ($c in $Command) {
        $answer = Invoke-GsmConsoleCommand -Record $Record -GameProfile $GameProfile -Command $c
        if ($errorPattern -and "$answer" -match $errorPattern) {
            Write-GsmLog -Level ERROR -Message "$What voor '$($Record.Name)' mislukt: '$c' gaf '$("$answer".Trim())'" @log -Result 'Failed'
            throw "$What mislukt: $("$answer".Trim())"
        }
    }
    Write-GsmLog -Message "$What voor '$($Record.Name)'" @log -Result 'Success'
    'Applied'
}

function Get-GameServerWhitelist {
    <#
    .SYNOPSIS
        Shows a server's whitelist: on or off, the players on it, and changes still waiting
        for the server to run. Works while the server is stopped too (reads the game's files).
    .EXAMPLE
        Get-GameServerWhitelist survival
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name)
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GsmWhitelistProfile -Record $rec
        $wl = $gameProfile.Whitelist
        $paths = [string[]]@($wl.File) + @($wl['StateFile'] | Where-Object { $_ })
        $files = Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.ReadDataFile `
            -ArgumentList $rec.Volume, $paths, (Get-GsmSetting).Backup.HelperImage
        $players = @()
        if ($files[$wl.File]) {
            try { $players = @(($files[$wl.File] | ConvertFrom-Json) | ForEach-Object { $_.name } | Where-Object { $_ } | Sort-Object) }
            catch { Write-GsmLog -Level WARNING -Message "Whitelist-bestand van '$Name' is ongeldig: $($_.Exception.Message)" -HostName $rec.Host -Server $Name -Action 'Whitelist' -Result 'Invalid' }
        }
        $enabled = $false
        if ($wl['StateFile'] -and $files[$wl.StateFile] -and $files[$wl.StateFile] -match $wl.StatePattern) { $enabled = $Matches[1] -eq 'true' }
        [pscustomobject]@{
            PSTypeName = 'Gsm.Whitelist'
            Name       = $Name
            Enabled    = $enabled
            Players    = $players
            Pending    = @(@($rec.PendingCommands) | Where-Object { $_ })
        }
    }
}

function Add-GameServerWhitelistPlayer {
    <#
    .SYNOPSIS
        Puts players on a server's whitelist (and switches the whitelist on with -Enable).
    .DESCRIPTION
        The server must know the name (Minecraft asks Mojang), so a typo gives an error. When the
        server is not running, the change is queued and done as soon as it runs (the scheduler,
        or the web interface, must be running for that).
    .EXAMPLE
        Add-GameServerWhitelistPlayer survival -Player Steve, Alex -Enable
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [Parameter(Mandatory)][string[]]$Player,
        [switch]$Enable
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GsmWhitelistProfile -Record $rec
        Test-GsmWhitelistPlayer -GameProfile $gameProfile -Player $Player
        if (-not $PSCmdlet.ShouldProcess($Name, "Op de whitelist zetten: $($Player -join ', ')")) { return }
        $commands = @($Player | ForEach-Object { $gameProfile.Whitelist['Add'] -f $_ })
        if ($Enable) { $commands += $gameProfile.Whitelist['On'] }
        $state = Send-GsmWhitelistCommand -Record $rec -GameProfile $gameProfile -Command $commands -What "Op de whitelist: $($Player -join ', ')$(if ($Enable) { ' (whitelist aan)' })"
        [pscustomobject]@{ Name = $Name; Players = $Player; Change = 'Add'; State = $state }
    }
}

function Remove-GameServerWhitelistPlayer {
    <#
    .SYNOPSIS
        Takes players off a server's whitelist.
    .EXAMPLE
        Remove-GameServerWhitelistPlayer survival -Player Steve
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [Parameter(Mandatory)][string[]]$Player
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GsmWhitelistProfile -Record $rec
        Test-GsmWhitelistPlayer -GameProfile $gameProfile -Player $Player
        if (-not $PSCmdlet.ShouldProcess($Name, "Van de whitelist halen: $($Player -join ', ')")) { return }
        $commands = @($Player | ForEach-Object { $gameProfile.Whitelist['Remove'] -f $_ })
        $state = Send-GsmWhitelistCommand -Record $rec -GameProfile $gameProfile -Command $commands -What "Van de whitelist: $($Player -join ', ')"
        [pscustomobject]@{ Name = $Name; Players = $Player; Change = 'Remove'; State = $state }
    }
}

function Enable-GameServerWhitelist {
    <#
    .SYNOPSIS
        Switches the whitelist on: only players on it can join.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name)
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GsmWhitelistProfile -Record $rec
        if (-not $PSCmdlet.ShouldProcess($Name, 'Whitelist aanzetten')) { return }
        $state = Send-GsmWhitelistCommand -Record $rec -GameProfile $gameProfile -Command $gameProfile.Whitelist['On'] -What 'Whitelist aan'
        [pscustomobject]@{ Name = $Name; Players = @(); Change = 'On'; State = $state }
    }
}

function Disable-GameServerWhitelist {
    <#
    .SYNOPSIS
        Switches the whitelist off: everyone who knows the address can join again.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name)
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GsmWhitelistProfile -Record $rec
        if (-not $PSCmdlet.ShouldProcess($Name, 'Whitelist uitzetten')) { return }
        $state = Send-GsmWhitelistCommand -Record $rec -GameProfile $gameProfile -Command $gameProfile.Whitelist['Off'] -What 'Whitelist uit'
        [pscustomobject]@{ Name = $Name; Players = @(); Change = 'Off'; State = $state }
    }
}

function Invoke-GsmPendingCommand {
    <#
    .SYNOPSIS
        Sends the queued console commands of a ready server (called by the scheduler).
        A command the game refuses is logged as an error and dropped, so it is not retried forever.
    #>
    param([Parameter(Mandatory)][string]$Name)
    $rec = Get-GsmServerRecord -Name $Name
    $queued = @(@($rec.PendingCommands) | Where-Object { $_ })
    if (-not $queued) { return 0 }
    $gameProfile = Get-GameProfile -Id $rec.Game
    $errorPattern = if ($gameProfile.PSObject.Properties['Whitelist'] -and $gameProfile.Whitelist) { $gameProfile.Whitelist['ErrorPattern'] } else { $null }
    $log = @{ HostName = $rec.Host; Server = $Name; Action = 'Whitelist' }
    $done = 0
    foreach ($c in $queued) {
        try { $answer = Invoke-GsmConsoleCommand -Record $rec -GameProfile $gameProfile -Command $c }
        catch {
            # Not reachable after all (e.g. just stopped): keep the rest for the next round.
            Write-GsmLog -Level WARNING -Message "Wachtend commando '$c' voor '$Name' nog niet verstuurd: $($_.Exception.Message)" @log -Result 'Retry'
            break
        }
        if ($errorPattern -and "$answer" -match $errorPattern) {
            Write-GsmLog -Level ERROR -Message "Wachtend commando '$c' voor '$Name' mislukt: $("$answer".Trim())" @log -Result 'Failed'
        }
        else {
            Write-GsmLog -Message "Wachtend commando '$c' uitgevoerd op '$Name'" @log -Result 'Success'
        }
        $done++
    }
    if ($done) {
        # Remove exactly the commands handled here; new ones may have been queued meanwhile.
        $null = Update-GsmServerRecord -Name $Name -Change {
            param($x)
            $all = @(@($x.PendingCommands) | Where-Object { $_ })
            $x.PendingCommands = @($all | Select-Object -Skip ([math]::Min($done, $all.Count)))
        }
    }
    $done
}
