function Invoke-GameServerMonitor {
    <#
    .SYNOPSIS
        Runs one monitoring round over all servers on all hosts (in parallel).
    .DESCRIPTION
        For every server that should be running:
        - healthcheck: container running + "ready" line seen since the last start
        - crashed: restart automatically, at most Restart.MaxAttempts times within
          Restart.WindowMinutes (settings.json); after that it gives up and logs an ERROR
        - status changes (missing, not ready, recovered) are logged once, not every round
        Meant to be called periodically (Start-GsmScheduler or the web interface).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $settings = Get-GsmSetting
    $records = @(Get-GsmServerRecord)
    if (-not $records) { return }
    $knownHosts = @(Get-GsmHost)
    $profiles = @{}
    foreach ($p in Get-GameProfile) { $profiles[$p.Id] = $p }

    # One MonitorState call per host, all hosts in parallel.
    $byHost = $records | Group-Object Host
    $hosts = @($knownHosts | Where-Object { $_.Name -in @($byHost | ForEach-Object Name) })
    $argumentMap = @{}
    foreach ($g in $byHost) {
        $items = foreach ($rec in $g.Group) {
            $pattern = if ($profiles.ContainsKey($rec.Game)) { $profiles[$rec.Game].ReadyPattern } else { '(?!)' }
            @{ Container = $rec.Container; ReadyPattern = $pattern; KnownReadyStart = $rec.ReadyForStart }
        }
        $argumentMap[$g.Name] = @(, [object[]]@($items))
    }
    $stateByHost = @{}
    if ($hosts) {
        foreach ($r in Invoke-GsmOnHost -GsmHost $hosts -ScriptBlock $script:HostScript.MonitorState -ArgumentMap $argumentMap) {
            if ($r.Success) { $stateByHost[$r.Host] = @($r.Output) }
        }
    }

    $toRestart = [System.Collections.Generic.List[string]]::new()
    foreach ($rec in $records | Sort-Object Host, Name) {
        $reachable = $stateByHost.ContainsKey($rec.Host)
        $state = if ($reachable) { $stateByHost[$rec.Host] | Where-Object { $_ -and $_.Container -eq $rec.Container } | Select-Object -First 1 } else { $null }
        $timeout = $settings.StartupTimeoutSeconds
        if ($profiles.ContainsKey($rec.Game) -and $profiles[$rec.Game].PSObject.Properties['StartupTimeoutSeconds']) {
            $timeout = $profiles[$rec.Game].StartupTimeoutSeconds
        }
        $d = Get-GsmMonitorDecision -Record $rec -State $state -HostReachable $reachable `
            -MaxAttempts $settings.Restart.MaxAttempts -WindowMinutes $settings.Restart.WindowMinutes -StartupTimeoutSeconds $timeout
        $restartAllowed = $d.Action -eq 'Restart' -and $PSCmdlet.ShouldProcess($rec.Name, 'Automatisch herstarten')

        $log = @{ HostName = $rec.Host; Server = $rec.Name; Action = 'Monitor' }

        # Write only the monitor's own fields, on a fresh copy of the record under its lock: a
        # stop that happened since this round started must not be undone, and is not a crash.
        $outcome = @{ Restart = $false; Status = $d.Status; Previous = $null; StartedBy = $null }
        $saved = Update-GsmServerRecord -Name $rec.Name -Change {
            param($fresh)
            $outcome.Previous = $fresh.LastMonitorStatus
            $outcome.StartedBy = $fresh.LastStartedBy
            if ($fresh.DesiredState -ne 'Running' -and $d.Status -notin 'Unknown', 'Stopped') {
                $outcome.Status = 'Stopped'   # stopped by the user while this round was running
            }
            elseif ($restartAllowed) {
                $fresh.RestartAttempts = @($d.Attempts | ForEach-Object { $_.ToString('o') })
                $fresh.LastRecoveredAt = (Get-Date).ToString('o')
                $outcome.Restart = $true
            }
            elseif ($d.Action -eq 'GiveUp') {
                $fresh.RecoveryFailed = $true
            }
            if ($outcome.Status -eq 'Healthy' -and $state) { $fresh.ReadyForStart = $state.StartedAt }
            $fresh.LastMonitorStatus = $outcome.Status
        }
        if (-not $saved) { continue }   # removed while this round was running
        $changed = $outcome.Status -ne $outcome.Previous

        if ($outcome.Restart) {
            Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'Restarting'
            $toRestart.Add($rec.Name)
        }
        elseif ($d.Action -eq 'GiveUp' -and $outcome.Status -eq 'GaveUp') {
            Write-GsmLog -Level ERROR -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'GaveUp'
        }
        elseif ($changed) {
            switch ($outcome.Status) {
                'Missing'  { Write-GsmLog -Level ERROR -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'Missing' }
                'NotReady' { Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'NotReady' }
                'Unknown'  { Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)': host '$($rec.Host)' niet bereikbaar" @log -Result 'Unknown' }
                'Healthy'  {
                    if ($outcome.StartedBy -eq 'monitor') {
                        Write-GsmLog -Message "Server '$($rec.Name)' is hersteld en weer klaar" @log -Result 'Recovered'
                    }
                }
            }
        }
        Write-GsmStatusSample -HostName $rec.Host -Server $rec.Name -Status $outcome.Status
        $action = if ($outcome.Restart) { 'Restart' } elseif ($outcome.Status -eq 'GaveUp') { $d.Action } else { 'None' }

        [pscustomobject]@{
            PSTypeName = 'Gsm.MonitorResult'
            Name       = $rec.Name
            Host       = $rec.Host
            Status     = $outcome.Status
            Action     = $action
            Message    = $d.Message
        }
    }

    # Restart after saving the records: Start re-reads them from disk.
    if ($toRestart.Count) {
        Invoke-GsmServerAction -Name $toRestart -Action Start -StartedBy 'monitor' -ErrorAction Continue
    }
}
