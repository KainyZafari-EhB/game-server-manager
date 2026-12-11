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
            $null = Update-GsmServerRecord -Name $n -Property @{ LastSaveAt = (Get-Date).ToString('o') }
        }
    }
}

function Get-GameServerOutput {
    <#
    .SYNOPSIS
        Shows what a server prints on its console (live server output), newest last.
    .DESCRIPTION
        Reads the container's log on its host. -After returns only lines newer than a Stamp from
        an earlier call (the web interface polls like this). -Follow keeps printing new lines
        until Ctrl+C, like 'tail -f'. Reading output is not written to the audit trail.
    .EXAMPLE
        Get-GameServerOutput survival -Tail 20
    .EXAMPLE
        Get-GameServerOutput vrienden -Follow
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [ValidateRange(1, 2000)][int]$Tail = 200,
        # A Stamp from an earlier result: only newer lines are returned.
        [string]$After,
        [switch]$Follow,
        [ValidateRange(1, 60)][int]$PollSeconds = 2
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GameProfile -Id $rec.Game
        $skip = Get-GsmOptional $gameProfile 'OutputSkipPattern'
        $gsmHost = Get-GsmHost -Name $rec.Host
        if ($After -and $null -eq (ConvertTo-GsmDockerTime $After)) { throw "Ongeldige tijd '$After' (verwacht een Stamp uit een eerder resultaat)." }

        $last = $After
        do {
            # 'since' is inclusive in Docker, so the line at $last itself comes back and is dropped by the parser.
            $raw = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Output -ArgumentList $rec.Container, "$last", $Tail
            $lines = @(ConvertFrom-GsmOutputLine -Lines @($raw) -After $last -SkipPattern $skip)
            if ($lines.Count) { $last = $lines[-1].Stamp }
            $lines
            if ($Follow) { Start-Sleep -Seconds $PollSeconds }
        } while ($Follow)
    }
}
