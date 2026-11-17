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

function Invoke-GsmConfirmedSave {
    <#
    .SYNOPSIS
        Sends the profile's Save command and waits until the game logs that the save is done.
    .OUTPUTS
        $true when the confirmation was seen, $false after the timeout.
        Throws when the command cannot be sent (e.g. the server is not running).
    #>
    param(
        [Parameter(Mandatory)]$Record,
        [Parameter(Mandatory)]$GameProfile,
        [int]$TimeoutSeconds = 15
    )
    $since = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $answer = Invoke-GsmConsoleCommand -Record $Record -GameProfile $GameProfile -Command (Get-GsmProfileCommand -GameProfile $GameProfile -Key 'Save')
    $pattern = $GameProfile.SaveConfirmPattern
    if ("$answer" -match $pattern) { return $true }
    $gsmHost = Get-GsmHost -Name $Record.Host
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 1
        if (Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.LogMatch -ArgumentList $Record.Container, $pattern, $since) { return $true }
    }
    $false
}
