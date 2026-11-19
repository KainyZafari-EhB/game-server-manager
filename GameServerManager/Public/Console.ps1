function Send-GameServerCommand {
    <#
    .SYNOPSIS
        Sends a console command to a running game server and returns its answer.
    .DESCRIPTION
        Only works for games whose profile has Console.Method = 'Exec' (e.g. Minecraft via rcon-cli).
        Every command is written to the audit trail.
    .EXAMPLE
        Send-GameServerCommand -Name survival -Command 'say Server herstart over 5 minuten'
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)][string]$Name,
        [Parameter(Mandatory)][string]$Command
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GameProfile -Id $rec.Game
        if ($null -eq (Get-GsmConsoleMethod -GameProfile $gameProfile)) { throw "Game '$($rec.Game)' ondersteunt (nog) geen console-commando's." }
        if (-not $PSCmdlet.ShouldProcess($Name, "Commando '$Command'")) { return }

        # 'stop' / 'shutdown' typed in the console: the user wants the server off, so it is not a
        # crash and the monitor must not start it again.
        $quit = @()
        if ($gameProfile.PSObject.Properties['QuitCommands'] -and $gameProfile.QuitCommands) { $quit = @($gameProfile.QuitCommands) }
        $firstWord = ("$Command".Trim() -split '\s+')[0]
        if ($firstWord -and $firstWord -in $quit) {
            $null = Update-GsmServerRecord -Name $Name -Change { param($x) $x.DesiredState = 'Stopped' }
            Write-GsmLog -Message "Commando '$Command' sluit '$Name' af: behandeld als stop (geen automatische herstart)" -HostName $rec.Host -Server $Name -Action 'StopServer' -Result 'Success'
        }

        try {
            $answer = Invoke-GsmConsoleCommand -Record $rec -GameProfile $gameProfile -Command $Command
        }
        catch {
            Write-GsmLog -Level ERROR -Message "Commando '$Command' op '$Name' mislukt: $($_.Exception.Message)" -HostName $rec.Host -Server $Name -Action 'SendCommand' -Result 'Failed'
            throw
        }
        Write-GsmLog -Message "Commando '$Command' uitgevoerd op '$Name'" -HostName $rec.Host -Server $Name -Action 'SendCommand' -Result 'Success'
        $answer
    }
}

function Save-GameServer {
    <#
    .SYNOPSIS
        Tells a running server to save its world to disk (used for automatic saves).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory, ValueFromPipelineByPropertyName)][string[]]$Name)
    process {
        foreach ($n in $Name) {
            $rec = Get-GsmServerRecord -Name $n
            if (-not $rec) { throw "Onbekende server '$n'." }
            $saveCommand = Get-GsmProfileCommand -GameProfile (Get-GameProfile -Id $rec.Game) -Key 'Save'
            if (-not $saveCommand) { throw "Game '$($rec.Game)' heeft geen save-commando." }
            if (-not $PSCmdlet.ShouldProcess($n, 'Save')) { continue }
            Send-GameServerCommand -Name $n -Command $saveCommand -Confirm:$false | Out-Null
            $null = Update-GsmServerRecord -Name $n -Change { param($x) $x.LastSaveAt = (Get-Date).ToString('o') }
        }
    }
}
