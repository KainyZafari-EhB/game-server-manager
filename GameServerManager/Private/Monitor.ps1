function Get-GsmMonitorDecision {
    <#
    .SYNOPSIS
        Decides what the monitor should do for one server (pure logic, no Docker calls).
    .OUTPUTS
        Status : Stopped | Unknown | Missing | Starting | Healthy | NotReady | Crashed | GaveUp
        Action : None | Restart | GiveUp
        Attempts : restart times inside the window (including the new one on Restart)
    #>
    param(
        [Parameter(Mandatory)]$Record,
        $State,
        [bool]$HostReachable = $true,
        [datetime]$Now = (Get-Date),
        [int]$MaxAttempts = 3,
        [int]$WindowMinutes = 30,
        [int]$StartupTimeoutSeconds = 300
    )
    $attempts = @(@($Record.RestartAttempts) | Where-Object { $_ } |
        ForEach-Object { [datetime]$_ } | Where-Object { $_ -gt $Now.AddMinutes(-$WindowMinutes) })

    $decide = {
        param($Status, $Action = 'None', $Message = '', $Attempts = $attempts)
        [pscustomobject]@{ Status = $Status; Action = $Action; Message = $Message; Attempts = [datetime[]]@($Attempts) }
    }

    if (-not $HostReachable) { return & $decide 'Unknown' 'None' 'Host niet bereikbaar' }
    if ($Record.DesiredState -ne 'Running') { return & $decide 'Stopped' }
    if ($null -eq $State -or -not $State.Exists) { return & $decide 'Missing' 'None' 'Container bestaat niet meer' }

    if (-not $State.Running) {
        if ($Record.RecoveryFailed) { return & $decide 'GaveUp' 'None' 'Wacht op manuele actie' }
        if ($attempts.Count -lt $MaxAttempts) {
            $n = $attempts.Count + 1
            return & $decide 'Crashed' 'Restart' "Gecrasht (exit code $($State.ExitCode)), herstartpoging $n/$MaxAttempts" (@($attempts) + $Now)
        }
        return & $decide 'GaveUp' 'GiveUp' "Gecrasht (exit code $($State.ExitCode)) en $MaxAttempts herstarts binnen $WindowMinutes min bereikt; manuele actie nodig"
    }

    if ($State.Ready) { return & $decide 'Healthy' }
    if ($null -ne $State.UptimeSeconds -and $State.UptimeSeconds -gt $StartupTimeoutSeconds) {
        return & $decide 'NotReady' 'None' "Draait al $($State.UptimeSeconds) s maar is nog niet klaar"
    }
    & $decide 'Starting'
}

function Test-GsmTaskDue {
    <#
    .SYNOPSIS
        True when IntervalMinutes have passed since Last (or since Since when it never ran).
        An interval of 0 disables the task.
    #>
    param($Last, $Since, [int]$IntervalMinutes, [datetime]$Now = (Get-Date))
    if ($IntervalMinutes -le 0) { return $false }
    $base = if ($Last) { [datetime]$Last } elseif ($Since) { [datetime]$Since } else { return $true }
    ($Now - $base).TotalMinutes -ge $IntervalMinutes
}
