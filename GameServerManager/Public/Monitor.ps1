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

        $log = @{ HostName = $rec.Host; Server = $rec.Name; Action = 'Monitor' }
        $previous = $rec.LastMonitorStatus
        $changed = $d.Status -ne $previous

        switch ($d.Action) {
            'Restart' {
                if ($PSCmdlet.ShouldProcess($rec.Name, 'Automatisch herstarten')) {
                    $rec.RestartAttempts = @($d.Attempts | ForEach-Object { $_.ToString('o') })
                    $rec.LastRecoveredAt = (Get-Date).ToString('o')
                    Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'Restarting'
                    $toRestart.Add($rec.Name)
                }
            }
            'GiveUp' {
                $rec.RecoveryFailed = $true
                Write-GsmLog -Level ERROR -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'GaveUp'
            }
            default {
                if ($changed) {
                    switch ($d.Status) {
                        'Missing'  { Write-GsmLog -Level ERROR -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'Missing' }
                        'NotReady' { Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'NotReady' }
                        'Unknown'  { Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)': host '$($rec.Host)' niet bereikbaar" @log -Result 'Unknown' }
                        'Healthy'  {
                            if ($rec.LastStartedBy -eq 'monitor') {
                                Write-GsmLog -Message "Server '$($rec.Name)' is hersteld en weer klaar" @log -Result 'Recovered'
                            }
                        }
                    }
                }
            }
        }

        if ($d.Status -eq 'Healthy' -and $state) { $rec.ReadyForStart = $state.StartedAt }
        $rec.LastMonitorStatus = $d.Status
        Save-GsmServerRecord -Record $rec
        Write-GsmStatusSample -HostName $rec.Host -Server $rec.Name -Status $d.Status

        [pscustomobject]@{
            PSTypeName = 'Gsm.MonitorResult'
            Name       = $rec.Name
            Host       = $rec.Host
            Status     = $d.Status
            Action     = $d.Action
            Message    = $d.Message
        }
    }

    # Restart after saving the records: Start re-reads them from disk.
    if ($toRestart.Count) {
        Invoke-GsmServerAction -Name $toRestart -Action Start -StartedBy 'monitor' -ErrorAction Continue
    }
}
