function Invoke-GsmServerAction {
    <#
    .SYNOPSIS
        Shared implementation of Start/Stop: groups servers per host and runs all hosts in parallel.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Name,
        [Parameter(Mandatory)][ValidateSet('Start', 'Stop')][string]$Action,
        [string]$StartedBy = 'user'
    )
    $settings = Get-GsmSetting
    $records = foreach ($n in $Name) {
        $rec = Get-GsmServerRecord -Name $n
        if (-not $rec) { throw "Onbekende server '$n'." }
        $rec
    }

    # A server that is still starting ignores the stop signal and gets killed after the
    # timeout (exit code 137), so let it finish starting first.
    if ($Action -eq 'Stop') {
        foreach ($rec in $records) {
            Wait-GsmServerReady -Record $rec -TimeoutSeconds $settings.StopWaitForReadySeconds
            Invoke-GsmStopCommand -Record $rec -TimeoutSeconds $settings.StopTimeoutSeconds
        }
    }

    $byHost = $records | Group-Object Host
    $hosts = @(Get-GsmHost -Name @($byHost.Name))
    $argumentMap = @{}
    foreach ($g in $byHost) {
        $containers = [string[]]@($g.Group.Container)
        $argumentMap[$g.Name] = if ($Action -eq 'Start') { @(, $containers) } else { @($containers, $settings.StopTimeoutSeconds) }
    }
    $sb = if ($Action -eq 'Start') { $script:HostScript.StartContainer } else { $script:HostScript.StopContainer }

    $failures = [System.Collections.Generic.List[string]]::new()
    foreach ($r in Invoke-GsmOnHost -GsmHost $hosts -ScriptBlock $sb -ArgumentMap $argumentMap) {
        $group = $byHost | Where-Object Name -eq $r.Host
        foreach ($rec in $group.Group) {
            if ($r.Success) {
                $rec.DesiredState = if ($Action -eq 'Start') { 'Running' } else { 'Stopped' }
                if ($Action -eq 'Start') { $rec.LastStartedBy = $StartedBy }
                if ($Action -eq 'Start' -and $StartedBy -eq 'user') {
                    # A manual start clears the crash history.
                    $rec.RestartAttempts = @(); $rec.LastRecoveredAt = $null; $rec.RecoveryFailed = $false
                }
                Save-GsmServerRecord -Record $rec
                Write-GsmLog -Message "Server '$($rec.Name)': $Action gelukt" -HostName $r.Host -Server $rec.Name -Action "${Action}Server" -Result 'Success'
            }
            else {
                $failures.Add("$($rec.Name) ($($r.Host)): $($r.Error)")
                Write-GsmLog -Level ERROR -Message "Server '$($rec.Name)': $Action mislukt: $($r.Error)" -HostName $r.Host -Server $rec.Name -Action "${Action}Server" -Result 'Failed'
            }
        }
    }
    if ($failures.Count) {
        Write-Error -Message ("$Action mislukt voor: " + ($failures -join '; '))
    }
}

function Wait-GsmServerReady {
    <#
    .SYNOPSIS
        Waits until a running server shows its ready line (or stops running, or the timeout passes).
    #>
    param([Parameter(Mandatory)]$Record, [int]$TimeoutSeconds = 120, [int]$PollSeconds = 3)
    $gameProfile = Get-GameProfile -Id $Record.Game
    $gsmHost = Get-GsmHost -Name $Record.Host
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $logged = $false
    while ($true) {
        $h = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Health -ArgumentList $Record.Container, $gameProfile.ReadyPattern
        if (-not $h.Running -or $h.Ready) { return }
        if ($sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            Write-GsmLog -Level WARNING -Message "Server '$($Record.Name)' nog niet klaar na $TimeoutSeconds s; toch stoppen" -HostName $Record.Host -Server $Record.Name -Action 'StopServer' -Result 'Timeout'
            return
        }
        if (-not $logged) {
            Write-GsmLog -Message "Server '$($Record.Name)' is nog aan het opstarten; wacht tot hij klaar is voor het stoppen" -HostName $Record.Host -Server $Record.Name -Action 'StopServer' -Result 'Waiting'
            $logged = $true
        }
        Start-Sleep -Seconds $PollSeconds
    }
}

function Invoke-GsmStopCommand {
    <#
    .SYNOPSIS
        For games whose profile has a StopCommand (Unturned: 'shutdown'): ask the server to
        save and quit by itself and wait until the container exited. docker stop follows anyway.
    #>
    param([Parameter(Mandatory)]$Record, [int]$TimeoutSeconds = 60, [int]$PollSeconds = 2)
    $gameProfile = Get-GameProfile -Id $Record.Game
    if (-not $gameProfile.PSObject.Properties['StopCommand'] -or -not $gameProfile.StopCommand) { return }
    $gsmHost = Get-GsmHost -Name $Record.Host
    $h = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Health -ArgumentList $Record.Container, $gameProfile.ReadyPattern
    if (-not $h.Running) { return }
    try {
        Invoke-GsmConsoleCommand -Record $Record -GameProfile $gameProfile -Command $gameProfile.StopCommand | Out-Null
    }
    catch {
        Write-GsmLog -Level WARNING -Message "Stopcommando naar '$($Record.Name)' mislukt, gewone stop: $($_.Exception.Message)" -HostName $Record.Host -Server $Record.Name -Action 'StopServer' -Result 'Failed'
        return
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        Start-Sleep -Seconds $PollSeconds
        $h = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Health -ArgumentList $Record.Container, $gameProfile.ReadyPattern
        if (-not $h.Running) { return }
    }
    Write-GsmLog -Level WARNING -Message "Server '$($Record.Name)' niet afgesloten na '$($gameProfile.StopCommand)' binnen $TimeoutSeconds s; docker stop" -HostName $Record.Host -Server $Record.Name -Action 'StopServer' -Result 'Timeout'
}
