# Whitelist: who may join a server (Minecraft has no server password; this takes its place).
# What the commands and files are comes from the game profile (Whitelist).

function Get-GsmWhitelistProfile {
    # The server record and the Whitelist part of its game profile; throws when the game has none.
    param([Parameter(Mandatory)][string]$Name)
    $rec = Get-GsmServerRecord -Name $Name
    if (-not $rec) { throw "Onbekende server '$Name'." }
    $gameProfile = Get-GameProfile -Id $rec.Game
    $wl = Get-GsmOptional $gameProfile 'Whitelist'
    if (-not $wl) { throw "Game '$($rec.Game)' heeft geen whitelist." }
    [pscustomobject]@{ Record = $rec; GameProfile = $gameProfile; Whitelist = $wl }
}

function Invoke-GsmWhitelistCommand {
    # Sends one whitelist command; the server must be running. Throws with the game's own answer
    # when it refuses (e.g. "That player does not exist").
    param([Parameter(Mandatory)]$Info, [Parameter(Mandatory)][string]$Command)
    $status = (Get-GameServer -Name $Info.Record.Name).Status
    if ($status -notin 'Running', 'Recovered') {
        throw "Server '$($Info.Record.Name)' draait niet. Start hem eerst: de whitelist wordt via de console van de server aangepast."
    }
    $answer = Send-GameServerCommand -Name $Info.Record.Name -Command $Command
    $pattern = Get-GsmOptional $Info.Whitelist 'ErrorPattern'
    if ($pattern -and "$answer" -match $pattern) { throw "De server weigerde '$Command': $("$answer".Trim())" }
    "$answer".Trim()
}

function Get-GameServerWhitelist {
    <#
    .SYNOPSIS
        Shows whether the whitelist of a server is on and who is on it.
    .DESCRIPTION
        Read from the server's own files, so this also works while the server is stopped.
        Enabled is $null when the server never started yet (the files do not exist then).
    .EXAMPLE
        Get-GameServerWhitelist -Name survival
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name)
    process {
        $info = Get-GsmWhitelistProfile -Name $Name
        $wl = $info.Whitelist
        $gsmHost = Get-GsmHost -Name $info.Record.Host
        $helper = (Get-GsmSetting).Backup.HelperImage
        $props = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.ReadVolumeFile -ArgumentList $info.Record.Volume, $wl.StateFile, $helper
        $enabled = $null
        if ($props) {
            $line = @($props -split '\r?\n' | Where-Object { $_ -match "^\s*$([regex]::Escape($wl.StateKey))\s*=" }) | Select-Object -Last 1
            if ($line) { $enabled = ($line -split '=', 2)[1].Trim() -eq 'true' }
        }
        $list = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.ReadVolumeFile -ArgumentList $info.Record.Volume, $wl.ListFile, $helper
        $players = @()
        if ("$list".Trim()) {
            try { $players = @($list | ConvertFrom-Json | ForEach-Object { $_.name } | Where-Object { $_ } | Sort-Object) }
            catch { Write-Warning "Whitelist-bestand van '$Name' is ongeldig: $($_.Exception.Message)" }
        }
        [pscustomobject]@{ Name = $Name; Enabled = $enabled; Players = $players }
    }
}

function Set-GameServerWhitelist {
    <#
    .SYNOPSIS
        Turns the whitelist of a running server on or off.
    .DESCRIPTION
        When it is on, only players on the list can join. Players who are online stay until they leave.
    .EXAMPLE
        Set-GameServerWhitelist -Name survival -Enabled $true
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory, Position = 0)][string]$Name, [Parameter(Mandatory, Position = 1)][bool]$Enabled)
    $info = Get-GsmWhitelistProfile -Name $Name
    $what = if ($Enabled) { 'Whitelist aanzetten' } else { 'Whitelist uitzetten' }
    if (-not $PSCmdlet.ShouldProcess($Name, $what)) { return }
    $command = if ($Enabled) { $info.Whitelist.On } else { $info.Whitelist.Off }
    $answer = Invoke-GsmWhitelistCommand -Info $info -Command $command
    Write-GsmLog -Message "Whitelist $(if ($Enabled) { 'aangezet' } else { 'uitgezet' }) voor '$Name'" -HostName $info.Record.Host -Server $Name -Action 'SetWhitelist' -Result 'Success'
    $answer
}

function Add-GameServerWhitelist {
    <#
    .SYNOPSIS
        Puts players on the whitelist of a running server.
    .DESCRIPTION
        The server looks each name up (Minecraft: at Mojang); a name that does not exist is refused.
        Names are checked against the profile's pattern before anything is sent.
    .EXAMPLE
        Add-GameServerWhitelist -Name survival -Player Kainy, Jan_2
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory, Position = 0)][string]$Name, [Parameter(Mandatory, Position = 1)][string[]]$Player)
    $info = Get-GsmWhitelistProfile -Name $Name
    $pattern = Get-GsmOptional $info.Whitelist 'PlayerNamePattern'
    $bad = @($Player | Where-Object { $pattern -and $_ -notmatch $pattern })
    if ($bad.Count) { throw "Ongeldige spelernaam: $($bad -join ', ') (3-16 letters, cijfers of _)." }
    foreach ($p in $Player) {
        if (-not $PSCmdlet.ShouldProcess($Name, "Speler '$p' op de whitelist zetten")) { continue }
        $answer = Invoke-GsmWhitelistCommand -Info $info -Command ($info.Whitelist.Add -f $p)
        Write-GsmLog -Message "Speler '$p' op de whitelist van '$Name' gezet" -HostName $info.Record.Host -Server $Name -Action 'WhitelistAdd' -Result 'Success'
        $answer
    }
}

function Remove-GameServerWhitelist {
    <#
    .SYNOPSIS
        Takes players off the whitelist of a running server.
    .EXAMPLE
        Remove-GameServerWhitelist -Name survival -Player Jan_2
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory, Position = 0)][string]$Name, [Parameter(Mandatory, Position = 1)][string[]]$Player)
    $info = Get-GsmWhitelistProfile -Name $Name
    $pattern = Get-GsmOptional $info.Whitelist 'PlayerNamePattern'
    $bad = @($Player | Where-Object { $pattern -and $_ -notmatch $pattern })
    if ($bad.Count) { throw "Ongeldige spelernaam: $($bad -join ', ')." }
    foreach ($p in $Player) {
        if (-not $PSCmdlet.ShouldProcess($Name, "Speler '$p' van de whitelist halen")) { continue }
        $answer = Invoke-GsmWhitelistCommand -Info $info -Command ($info.Whitelist.Remove -f $p)
        Write-GsmLog -Message "Speler '$p' van de whitelist van '$Name' gehaald" -HostName $info.Record.Host -Server $Name -Action 'WhitelistRemove' -Result 'Success'
        $answer
    }
}
