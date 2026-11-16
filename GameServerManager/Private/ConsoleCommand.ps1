function Invoke-GsmConsoleCommand {
    <#
    .SYNOPSIS
        Sends one console command to a server, using the profile's console method (no audit log).
    #>
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile, [Parameter(Mandatory)][string]$Command)
    $gsmHost = Get-GsmHost -Name $Record.Host
    switch (Get-GsmConsoleMethod -GameProfile $GameProfile) {
        'Exec' {
            $console = $GameProfile.Console
            $wait = if ($console.ContainsKey('WaitMilliseconds')) { [int]$console.WaitMilliseconds } else { 0 }
            Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.ExecCommand `
                -ArgumentList $Record.Container, (Get-GsmConsolePrefix -GameProfile $GameProfile), $Command, $wait
        }
        default { throw "Game '$($Record.Game)' ondersteunt (nog) geen console-commando's." }
    }
}
