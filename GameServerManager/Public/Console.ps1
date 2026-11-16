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
        $prefix = Get-GsmConsolePrefix -GameProfile $gameProfile
        if ($null -eq $prefix) { throw "Game '$($rec.Game)' ondersteunt (nog) geen console-commando's." }
        if (-not $PSCmdlet.ShouldProcess($Name, "Commando '$Command'")) { return }

        $gsmHost = Get-GsmHost -Name $rec.Host
        try {
            $answer = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.ExecCommand -ArgumentList $rec.Container, $prefix, $Command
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
            $rec.LastSaveAt = (Get-Date).ToString('o')
            Save-GsmServerRecord -Record $rec
        }
    }
}
