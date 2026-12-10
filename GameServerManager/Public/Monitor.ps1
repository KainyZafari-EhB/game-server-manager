function Invoke-GameServerMonitor {
    <#
    .SYNOPSIS
        Runs one monitoring round over all servers on all hosts (in parallel).
    .DESCRIPTION
        For every server that should be running:
        - healthcheck: container running + "ready" line seen since the last start
        - crashed: restart automatically, at most Restart.MaxAttempts times within
          Restart.WindowMinutes (settings.json); after that it gives up and logs an ERROR
        - games with a Steam query (Unturned): a ready server is also asked for its players;
          no answer several rounds in a row = Unresponsive, and later a restart (Query in settings.json)
        - status changes (missing, not ready, recovered) are logged once, not every round
        - warnings the game server prints itself (profile OutputAlerts, e.g. Minecraft's
          "Can't keep up!") become log entries: each kind at most once per OutputAlerts.RepeatMinutes
        Meant to be called periodically (Start-GsmScheduler or the web interface).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $settings = Get-GsmSetting
    # Docker state is a snapshot from this moment; desired-state changes after it are left to the next round.
    $roundStart = Get-Date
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

    # Steam query for ready servers of games that have one: again one call per host, in parallel.
    $stateOf = @{}
    foreach ($rec in $records) {
        $stateOf[$rec.Name] = if ($stateByHost.ContainsKey($rec.Host)) { $stateByHost[$rec.Host] | Where-Object { $_ -and $_.Container -eq $rec.Container } | Select-Object -First 1 } else { $null }
    }
    $queryPort = @{}
    foreach ($rec in $records) {
        $st = $stateOf[$rec.Name]
        if (-not ($st -and $st.Ready -and $rec.DesiredState -eq 'Running' -and $profiles.ContainsKey($rec.Game))) { continue }
        $port = Get-GsmQueryPort -Record $rec -GameProfile $profiles[$rec.Game]
        if ($port) { $queryPort[$rec.Name] = $port }
    }
    $queryOf = @{}
    if ($queryPort.Count) {
        $queryMap = @{}
        foreach ($g in @($records | Where-Object { $queryPort.ContainsKey($_.Name) } | Group-Object Host)) {
            $queryMap[$g.Name] = @(([int[]]@($g.Group | ForEach-Object { $queryPort[$_.Name] })), [int]$settings.Query.TimeoutMilliseconds)
        }
        $queryHosts = @($knownHosts | Where-Object { $queryMap.ContainsKey($_.Name) })
        foreach ($r in Invoke-GsmOnHost -GsmHost $queryHosts -ScriptBlock $script:HostScript.SteamQuery -ArgumentMap $queryMap) {
            if (-not $r.Success) { continue }
            foreach ($raw in @($r.Output)) {
                $rec = $records | Where-Object { $_.Host -eq $r.Host -and $queryPort[$_.Name] -eq $raw.Port } | Select-Object -First 1
                if ($rec) { $queryOf[$rec.Name] = ConvertTo-GsmQueryResult -Server $rec.Name -HostName $r.Host -Raw $raw }
            }
        }
    }

    # CPU/RAM of every running server, for the charts: one docker stats call per host, in parallel.
    $statOf = @{}
    $statsMap = @{}
    foreach ($g in @($records | Where-Object { $stateOf[$_.Name] -and $stateOf[$_.Name].Running } | Group-Object Host)) {
        $statsMap[$g.Name] = @(, [string[]]@($g.Group.Container))
    }
    if ($statsMap.Count) {
        $statsHosts = @($knownHosts | Where-Object { $statsMap.ContainsKey($_.Name) })
        foreach ($r in Invoke-GsmOnHost -GsmHost $statsHosts -ScriptBlock $script:HostScript.ContainerStats -ArgumentMap $statsMap) {
            if (-not $r.Success) { continue }
            foreach ($line in @($r.Output)) {
                $st = if ($line) { ConvertFrom-GsmDockerStat -Line $line } else { $null }
                if ($st) { $statOf["$($r.Host)/$($st.Container)"] = $st }
            }
        }
    }

    # Warnings the game server printed since the last round (profile OutputAlerts), e.g. Minecraft's
    # "Can't keep up!": one docker logs call per host for all its running servers, in parallel.
    $alertSettings = $settings['OutputAlerts']
    if ($alertSettings -and (Get-GsmOptional $alertSettings 'Enabled')) {
        $watch = @($records | Where-Object {
            $stateOf[$_.Name] -and $stateOf[$_.Name].Running -and $profiles.ContainsKey($_.Game) -and (Get-GsmOptional $profiles[$_.Game] 'OutputAlerts')
        })
        $outputMap = @{}
        foreach ($g in @($watch | Group-Object Host)) {
            $items = foreach ($rec in $g.Group) {
                # First round after a start: from the start of this run, not the whole history.
                $since = if ($rec.OutputReadUntil) { $rec.OutputReadUntil } else { $stateOf[$rec.Name].StartedAt }
                @{ Container = $rec.Container; Since = "$since"; Tail = 1000 }
            }
            $outputMap[$g.Name] = @(, [object[]]@($items))
        }
        if ($outputMap.Count) {
            $outputHosts = @($knownHosts | Where-Object { $outputMap.ContainsKey($_.Name) })
            foreach ($r in Invoke-GsmOnHost -GsmHost $outputHosts -ScriptBlock $script:HostScript.OutputSince -ArgumentMap $outputMap) {
                if (-not $r.Success) { continue }
                foreach ($o in @($r.Output | Where-Object { $_ -and $_.Ok })) {
                    $rec = $watch | Where-Object { $_.Host -eq $r.Host -and $_.Container -eq $o.Container } | Select-Object -First 1
                    if (-not $rec) { continue }
                    $after = if ($rec.OutputReadUntil) { "$($rec.OutputReadUntil)" } else { $null }
                    if ($after -and $null -eq (ConvertTo-GsmDockerTime $after)) { $after = $null }
                    $lines = @(ConvertFrom-GsmOutputLine -Lines @($o.Lines) -After $after)
                    if (-not $lines.Count) { continue }
                    $rec.OutputReadUntil = $lines[-1].Stamp
                    $alerts = @(Find-GsmOutputAlert -Lines $lines -Rules @(Get-GsmOptional $profiles[$rec.Game] 'OutputAlerts'))
                    if (-not $alerts.Count) { continue }
                    $state = @{}
                    if ($rec.OutputAlerts) { foreach ($p in $rec.OutputAlerts.PSObject.Properties) { $state[$p.Name] = @{ LastLogged = $p.Value.LastLogged; Suppressed = [int]$p.Value.Suppressed } } }
                    if ($rec.OutputAlerts -is [hashtable]) { $state = $rec.OutputAlerts }
                    foreach ($a in Select-GsmOutputAlertToLog -Alerts $alerts -State $state -RepeatMinutes ([int](Get-GsmOptional $alertSettings 'RepeatMinutes'))) {
                        $result = if ($a.Level -eq 'ERROR') { 'Error' } else { 'Warning' }
                        Write-GsmLog -Level $a.Level -Message (Format-GsmOutputAlertMessage -Server $rec.Name -Alert $a) -HostName $rec.Host -Server $rec.Name -Action 'Output' -Result $result
                    }
                    $rec.OutputAlerts = $state
                }
            }
        }
    }

    $toRestart = [System.Collections.Generic.List[string]]::new()
    $toRecycle = [System.Collections.Generic.List[string]]::new()   # running but not answering: stop + start
    $justReady = [System.Collections.Generic.List[string]]::new()   # ready for the first time since its start
    foreach ($snap in $records | Sort-Object Host, Name) {
        # Decide and save under the server's lock, on a fresh copy of the record: the user may have
        # stopped, started or removed the server while the hosts were being asked.
        $lock = Enter-GsmLock -Name "server-$($snap.Name)"
        try {
            $rec = Get-GsmServerRecord -Name $snap.Name
            if (-not $rec) { continue }   # removed during this round: do not recreate it
            if ($rec.Host -ne $snap.Host) { continue }   # moved during this round: the state is of the old host
            # Started or stopped by the user after this round asked the hosts: the next round decides.
            if ($rec.DesiredStateChangedAt -and [datetime]$rec.DesiredStateChangedAt -gt $roundStart) { continue }
            # What this round read from the output (see above) was noted on the snapshot.
            $rec.OutputReadUntil = $snap.OutputReadUntil
            $rec.OutputAlerts = $snap.OutputAlerts

            $reachable = $stateByHost.ContainsKey($rec.Host)
            $state = $stateOf[$rec.Name]
            $query = if ($queryOf.ContainsKey($rec.Name)) { $queryOf[$rec.Name] } else { $null }
            $queryOk = if ($query) { [Nullable[bool]]$query.Responding } else { $null }
            $timeout = $settings.StartupTimeoutSeconds
            if ($profiles.ContainsKey($rec.Game) -and $profiles[$rec.Game].PSObject.Properties['StartupTimeoutSeconds']) {
                $timeout = $profiles[$rec.Game].StartupTimeoutSeconds
            }
            $d = Get-GsmMonitorDecision -Record $rec -State $state -HostReachable $reachable `
                -MaxAttempts $settings.Restart.MaxAttempts -WindowMinutes $settings.Restart.WindowMinutes -StartupTimeoutSeconds $timeout `
                -QueryOk $queryOk -QueryFailures ([int]$rec.QueryFailures) -QueryWarnAfter $settings.Query.WarnAfter -QueryRestartAfter $settings.Query.RestartAfter

            $log = @{ HostName = $rec.Host; Server = $rec.Name; Action = 'Monitor' }
            $previous = $rec.LastMonitorStatus
            $changed = $d.Status -ne $previous

            switch ($d.Action) {
                'Restart' {
                    if ($PSCmdlet.ShouldProcess($rec.Name, 'Automatisch herstarten')) {
                        $rec.RestartAttempts = @($d.Attempts | ForEach-Object { $_.ToString('o') })
                        $rec.LastRecoveredAt = (Get-Date).ToString('o')
                        Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'Restarting'
                        if ($d.Status -eq 'Unresponsive') { $toRecycle.Add($rec.Name) } else { $toRestart.Add($rec.Name) }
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
                            'Unresponsive' { Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)': $($d.Message)" @log -Result 'Unresponsive' }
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

            if ($d.Status -eq 'Healthy' -and $state) {
                if ($rec.ReadyForStart -ne $state.StartedAt) { $justReady.Add($rec.Name) }
                $rec.ReadyForStart = $state.StartedAt
            }
            $rec.LastMonitorStatus = $d.Status
            $rec.QueryFailures = $d.QueryFailures
            $rec.LastQuery = if ($query) {
                [ordered]@{ At = (Get-Date).ToString('o'); Responding = $query.Responding; Players = $query.Players; MaxPlayers = $query.MaxPlayers; Error = $query.Error }
            } else { $null }
            Save-GsmServerRecord -Record $rec
        }
        finally { $lock.Dispose() }
        Write-GsmStatusSample -HostName $rec.Host -Server $rec.Name -Status $d.Status
        $stat = $statOf["$($rec.Host)/$($rec.Container)"]
        if ($stat) { Write-GsmStatsSample -HostName $rec.Host -Server $rec.Name -Stat $stat }

        [pscustomobject]@{
            PSTypeName = 'Gsm.MonitorResult'
            Name       = $rec.Name
            Host       = $rec.Host
            Status     = $d.Status
            Action     = $d.Action
            Message    = $d.Message
            Players    = if ($query) { $query.Players } else { $null }
        }
    }

    # Restart after saving the records: Start re-reads them from disk.
    if ($toRestart.Count) {
        Invoke-GsmServerAction -Name $toRestart -Action Start -StartedBy 'monitor' -ErrorAction Continue
    }
    if ($toRecycle.Count) {
        # -StartedBy monitor: a stop that is part of a restart keeps the desired state Running.
        Invoke-GsmServerAction -Name $toRecycle -Action Stop -StartedBy 'monitor' -ErrorAction Continue
        Invoke-GsmServerAction -Name $toRecycle -Action Start -StartedBy 'monitor' -ErrorAction Continue
    }

    # A server that has just started: make its name lists for the action buttons that come from the
    # running server (Minecraft items, a few seconds), so the server page does not wait for them.
    foreach ($n in $justReady) {
        $rec = $records | Where-Object Name -eq $n | Select-Object -First 1
        $lists = if ($rec -and $profiles.ContainsKey($rec.Game)) { Get-GsmOptional $profiles[$rec.Game] 'Catalogs' } else { $null }
        if (-not $lists) { continue }
        foreach ($c in @($lists.Keys)) {
            if (-not (Get-GsmOptional $lists[$c] 'Script')) { continue }
            try { Get-GameServerCatalog -Name $n -Catalog $c | Out-Null }
            catch { Write-GsmLog -Level DEBUG -Message "Lijst '$c' van '$n' maken mislukt: $($_.Exception.Message)" -Server $n -Action 'Catalog' -Result 'Failed' }
        }
    }

    # A server that has just started: is there a newer version? (says so once per new version)
    if ($justReady.Count -and (Get-GsmOptional $settings.UpdateCheck 'OnStart')) {
        foreach ($n in $justReady) {
            try { Test-GameServerUpdate -Name $n | Out-Null }
            catch { Write-GsmLog -Level DEBUG -Message "Versiecontrole van '$n' mislukt: $($_.Exception.Message)" -Server $n -Action 'Update' -Result 'Skipped' }
        }
    }
}

function Test-GameServerQuery {
    <#
    .SYNOPSIS
        Asks a server for its name and players with the Steam server query (A2S_INFO), the way
        the server list in the game does it.
    .DESCRIPTION
        Only for games whose profile has a Query (Unturned). The host asks its own port, so the
        answer shows that the game itself responds, not just that the container runs.
        Responding is $false (with Error) when no answer came within the timeout.
    .EXAMPLE
        Test-GameServerQuery vrienden | Format-List
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Name,
        [ValidateRange(100, 30000)][int]$TimeoutMilliseconds = 2000
    )
    process {
        foreach ($n in $Name) {
            $rec = Get-GsmServerRecord -Name $n
            if (-not $rec) { throw "Onbekende server '$n'." }
            $port = Get-GsmQueryPort -Record $rec -GameProfile (Get-GameProfile -Id $rec.Game)
            if (-not $port) { throw "Game '$($rec.Game)' heeft geen Steam-query." }
            $raw = Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.SteamQuery `
                -ArgumentList ([int[]]@($port)), $TimeoutMilliseconds
            ConvertTo-GsmQueryResult -Server $n -HostName $rec.Host -Raw @($raw)[0]
        }
    }
}

function Get-GameServerUsage {
    <#
    .SYNOPSIS
        CPU and memory use of a server over time (one measurement per monitor round).
    .DESCRIPTION
        The monitor (scheduler or web interface) measures every running server each round with
        docker stats and keeps the numbers with the logs (same retention). CpuPercent: 100 = one
        full CPU core. -Now takes a fresh measurement instead of reading the history.
    .EXAMPLE
        Get-GameServerUsage survival -Hours 6 | Measure-Object CpuPercent -Average -Maximum
    .EXAMPLE
        Get-GameServerUsage survival -Now
    #>
    [CmdletBinding(DefaultParameterSetName = 'History')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [Parameter(ParameterSetName = 'History')][ValidateRange(1, 720)][int]$Hours = 24,
        [Parameter(Mandatory, ParameterSetName = 'Now')][switch]$Now
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        if ($Now) {
            $lines = @(Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.ContainerStats -ArgumentList (, [string[]]@($rec.Container)))
            $stat = $lines | ForEach-Object { ConvertFrom-GsmDockerStat -Line $_ } | Where-Object { $_ -and $_.Container -eq $rec.Container } | Select-Object -First 1
            if (-not $stat) { throw "Geen meting voor '$Name': draait de server?" }
            return [pscustomobject]@{ PSTypeName = 'Gsm.StatsSample'; Time = Get-Date; CpuPercent = $stat.CpuPercent; MemoryMB = $stat.MemoryMB; MemoryLimitMB = $stat.MemoryLimitMB }
        }
        Read-GsmStatsSample -HostName $rec.Host -Server $Name -Since (Get-Date).AddHours(-$Hours)
    }
}
