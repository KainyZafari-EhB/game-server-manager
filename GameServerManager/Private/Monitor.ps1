function Get-GsmMonitorDecision {
    <#
    .SYNOPSIS
        Decides what the monitor should do for one server (pure logic, no Docker calls).
    .DESCRIPTION
        QueryOk is the result of the Steam query this round ($null when the game has none or the
        server is not ready yet). A ready server that does not answer is still Healthy for the
        first QueryWarnAfter-1 rounds (the query port opens a bit after the ready line), then
        Unresponsive, and after QueryRestartAfter rounds in a row it is restarted, within the same
        restart limit as a crash (QueryRestartAfter 0 = never restart).
    .OUTPUTS
        Status : Stopped | Unknown | Missing | Starting | Healthy | NotReady | Unresponsive | Crashed | GaveUp
        Action : None | Restart | GiveUp
        Attempts : restart times inside the window (including the new one on Restart)
        QueryFailures : unanswered queries in a row, to remember for the next round
    #>
    param(
        [Parameter(Mandatory)]$Record,
        $State,
        [bool]$HostReachable = $true,
        [datetime]$Now = (Get-Date),
        [int]$MaxAttempts = 3,
        [int]$WindowMinutes = 30,
        [int]$StartupTimeoutSeconds = 300,
        [Nullable[bool]]$QueryOk,
        [int]$QueryFailures = 0,
        [int]$QueryWarnAfter = 2,
        [int]$QueryRestartAfter = 5
    )
    $attempts = @(@($Record.RestartAttempts) | Where-Object { $_ } |
        ForEach-Object { [datetime]$_ } | Where-Object { $_ -gt $Now.AddMinutes(-$WindowMinutes) })

    $decide = {
        param($Status, $Action = 'None', $Message = '', $Attempts = $attempts, [int]$Failures = 0)
        [pscustomobject]@{ Status = $Status; Action = $Action; Message = $Message; Attempts = [datetime[]]@($Attempts); QueryFailures = $Failures }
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

    if ($State.Ready) {
        if ($null -eq $QueryOk -or $QueryOk) { return & $decide 'Healthy' }
        $failures = $QueryFailures + 1
        if ($QueryRestartAfter -gt 0 -and $failures -ge $QueryRestartAfter) {
            if ($attempts.Count -lt $MaxAttempts) {
                $n = $attempts.Count + 1
                return & $decide 'Unresponsive' 'Restart' "Reageert $failures keer na elkaar niet op de Steam-query, herstartpoging $n/$MaxAttempts" (@($attempts) + $Now) 0
            }
            return & $decide 'Unresponsive' 'None' "Reageert niet op de Steam-query en $MaxAttempts herstarts binnen $WindowMinutes min bereikt; manuele actie nodig" $attempts $failures
        }
        if ($failures -ge $QueryWarnAfter) {
            return & $decide 'Unresponsive' 'None' "Draait, maar reageert $failures keer na elkaar niet op de Steam-query" $attempts $failures
        }
        return & $decide 'Healthy' 'None' '' $attempts $failures
    }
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
