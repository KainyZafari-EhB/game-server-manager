function Invoke-GsmServerAction {
    <#
    .SYNOPSIS
        Shared implementation of Start/Stop: groups servers per host and runs all hosts in parallel.
    .DESCRIPTION
        Stop first records the wish (DesiredState = Stopped), then stops: if the monitor looks
        while the server is shutting down, it sees a server that should be stopped instead of
        a crash, and does not start it again.
        Start (by a user) first checks that each host has enough free RAM for the servers that
        are not running yet. A start by the monitor is skipped when the user stopped the server
        in the meantime.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Name,
        [Parameter(Mandatory)][ValidateSet('Start', 'Stop')][string]$Action,
        [ValidateSet('user', 'monitor')][string]$StartedBy = 'user'
    )
    $settings = Get-GsmSetting
    $records = @(foreach ($n in $Name) {
        $rec = Get-GsmServerRecord -Name $n
        if (-not $rec) { throw "Onbekende server '$n'." }
        $rec
    })
    $failures = [System.Collections.Generic.List[string]]::new()

    if ($Action -eq 'Stop') {
        foreach ($rec in $records) {
            $null = Update-GsmServerRecord -Name $rec.Name -Change { param($r) $r.DesiredState = 'Stopped' }
        }
        # A server that is still starting ignores the stop signal and gets killed after the
        # timeout (exit code 137), so let it finish starting first. All servers wait at the same time.
        Wait-GsmServerReady -Record $records -TimeoutSeconds $settings.StopWaitForReadySeconds
        Invoke-GsmStopCommand -Record $records -TimeoutSeconds $settings.StopTimeoutSeconds
    }
    elseif ($StartedBy -eq 'monitor') {
        # The user may have stopped the server since the monitor decided to restart it.
        $records = @($records | Where-Object { (Get-GsmServerRecord -Name $_.Name).DesiredState -eq 'Running' })
    }
    else {
        foreach ($problem in Test-GsmStartResource -Record $records) {
            $failures.Add($problem.Message)
            Write-GsmLog -Level WARNING -Message "Server '$($problem.Name)' niet gestart: $($problem.Message)" -HostName $problem.Host -Server $problem.Name -Action 'StartServer' -Result 'Rejected'
            $records = @($records | Where-Object Name -ne $problem.Name)
        }
    }

    if ($records) {
        $byHost = $records | Group-Object Host
        $hosts = @(Get-GsmHost -Name @($byHost.Name))
        $argumentMap = @{}
        foreach ($g in $byHost) {
            $containers = [string[]]@($g.Group.Container)
            $argumentMap[$g.Name] = if ($Action -eq 'Start') { @(, $containers) } else { @($containers, $settings.StopTimeoutSeconds) }
        }
        $sb = if ($Action -eq 'Start') { $script:HostScript.StartContainer } else { $script:HostScript.StopContainer }

        foreach ($r in Invoke-GsmOnHost -GsmHost $hosts -ScriptBlock $sb -ArgumentMap $argumentMap) {
            $group = $byHost | Where-Object Name -eq $r.Host
            foreach ($rec in $group.Group) {
                if ($r.Success) {
                    if ($Action -eq 'Start') {
                        $null = Update-GsmServerRecord -Name $rec.Name -Change {
                            param($x)
                            $x.DesiredState = 'Running'
                            $x.LastStartedBy = $StartedBy
                            if ($StartedBy -eq 'user') {
                                # A manual start clears the crash history.
                                $x.RestartAttempts = @(); $x.LastRecoveredAt = $null; $x.RecoveryFailed = $false
                            }
                        }
                    }
                    Write-GsmLog -Message "Server '$($rec.Name)': $Action gelukt" -HostName $r.Host -Server $rec.Name -Action "${Action}Server" -Result 'Success'
                }
                else {
                    $failures.Add("$($rec.Name) ($($r.Host)): $($r.Error)")
                    Write-GsmLog -Level ERROR -Message "Server '$($rec.Name)': $Action mislukt: $($r.Error)" -HostName $r.Host -Server $rec.Name -Action "${Action}Server" -Result 'Failed'
                }
            }
        }
    }
    if ($failures.Count) {
        Write-Error -Message ("$Action mislukt voor: " + ($failures -join '; '))
    }
}

function Test-GsmStartResource {
    <#
    .SYNOPSIS
        Checks that each host has enough free RAM for the servers about to be started.
    .OUTPUTS
        One object (Name, Host, Message) per server that cannot start. Servers that already
        run, and hosts whose resources cannot be read, are not checked (the start itself then
        reports the problem).
    #>
    param([Parameter(Mandatory)][object[]]$Record)
    $status = @{}
    foreach ($s in @(Get-GameServer -Name @($Record.Name))) { $status[$s.Name] = $s.Status }
    $toCheck = @($Record | Where-Object { $status[$_.Name] -notin 'Running', 'Recovered', 'Unknown' })
    if (-not $toCheck) { return }

    $free = @{}
    foreach ($r in Invoke-GsmOnHost -GsmHost @(Get-GsmHost -Name @($toCheck.Host | Sort-Object -Unique)) -ScriptBlock $script:HostScript.Resources) {
        if ($r.Success -and $r.Output -and $null -ne $r.Output.FreeMemoryGB) { $free[$r.Host] = [double]$r.Output.FreeMemoryGB }
    }
    foreach ($g in $toCheck | Group-Object Host) {
        if (-not $free.ContainsKey($g.Name)) { continue }
        $left = $free[$g.Name]
        # Smallest servers first, so as many as possible fit.
        foreach ($rec in $g.Group | Sort-Object { [double]$_.MemoryGB }) {
            $need = [double]$rec.MemoryGB
            if ($need -le $left) { $left -= $need; continue }
            [pscustomobject]@{
                Name    = $rec.Name
                Host    = $g.Name
                Message = "$($rec.Name): Onvoldoende RAM op '$($g.Name)': $([math]::Round($left, 1)) GB vrij, $need GB nodig"
            }
        }
    }
}

function Wait-GsmServerReady {
    <#
    .SYNOPSIS
        Waits until running servers show their ready line (or stop running, or the timeout
        passes). Several servers wait at the same time, so the total wait is the longest one.
    #>
    param([Parameter(Mandatory)][object[]]$Record, [int]$TimeoutSeconds = 120, [int]$PollSeconds = 3)
    $pending = [System.Collections.Generic.List[object]]::new()
    foreach ($rec in $Record) { $pending.Add($rec) }
    $logged = @{}
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($pending.Count) {
        foreach ($rec in @($pending)) {
            $gameProfile = Get-GameProfile -Id $rec.Game
            $h = Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.Health -ArgumentList $rec.Container, $gameProfile.ReadyPattern
            if (-not $h.Running -or $h.Ready) { $null = $pending.Remove($rec); continue }
            if ($sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)' nog niet klaar na $TimeoutSeconds s; toch stoppen" -HostName $rec.Host -Server $rec.Name -Action 'StopServer' -Result 'Timeout'
                $null = $pending.Remove($rec)
                continue
            }
            if (-not $logged[$rec.Name]) {
                Write-GsmLog -Message "Server '$($rec.Name)' is nog aan het opstarten; wacht tot hij klaar is voor het stoppen" -HostName $rec.Host -Server $rec.Name -Action 'StopServer' -Result 'Waiting'
                $logged[$rec.Name] = $true
            }
        }
        if ($pending.Count) { Start-Sleep -Seconds $PollSeconds }
    }
}

function Invoke-GsmStopCommand {
    <#
    .SYNOPSIS
        For games whose profile has a StopCommand (Unturned: 'shutdown'): ask the servers to
        save and quit by themselves and wait until their containers exited (all at the same
        time). docker stop follows anyway.
    #>
    param([Parameter(Mandatory)][object[]]$Record, [int]$TimeoutSeconds = 60, [int]$PollSeconds = 2)
    $waiting = [System.Collections.Generic.List[object]]::new()
    foreach ($rec in $Record) {
        $gameProfile = Get-GameProfile -Id $rec.Game
        if (-not $gameProfile.PSObject.Properties['StopCommand'] -or -not $gameProfile.StopCommand) { continue }
        $h = Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.Health -ArgumentList $rec.Container, $gameProfile.ReadyPattern
        if (-not $h.Running) { continue }
        try {
            Invoke-GsmConsoleCommand -Record $rec -GameProfile $gameProfile -Command $gameProfile.StopCommand | Out-Null
            $waiting.Add($rec)
        }
        catch {
            Write-GsmLog -Level WARNING -Message "Stopcommando naar '$($rec.Name)' mislukt, gewone stop: $($_.Exception.Message)" -HostName $rec.Host -Server $rec.Name -Action 'StopServer' -Result 'Failed'
        }
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($waiting.Count -and $sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        Start-Sleep -Seconds $PollSeconds
        foreach ($rec in @($waiting)) {
            $gameProfile = Get-GameProfile -Id $rec.Game
            $h = Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.Health -ArgumentList $rec.Container, $gameProfile.ReadyPattern
            if (-not $h.Running) { $null = $waiting.Remove($rec) }
        }
    }
    foreach ($rec in $waiting) {
        $gameProfile = Get-GameProfile -Id $rec.Game
        Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)' niet afgesloten na '$($gameProfile.StopCommand)' binnen $TimeoutSeconds s; docker stop" -HostName $rec.Host -Server $rec.Name -Action 'StopServer' -Result 'Timeout'
    }
}
