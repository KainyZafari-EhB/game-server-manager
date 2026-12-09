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

    $toRestart = [System.Collections.Generic.List[string]]::new()
    $toRecycle = [System.Collections.Generic.List[string]]::new()   # running but not answering: stop + start
    foreach ($rec in $records | Sort-Object Host, Name) {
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

        if ($d.Status -eq 'Healthy' -and $state) { $rec.ReadyForStart = $state.StartedAt }
        $rec.LastMonitorStatus = $d.Status
        $rec.QueryFailures = $d.QueryFailures
        $rec.LastQuery = if ($query) {
            [ordered]@{ At = (Get-Date).ToString('o'); Responding = $query.Responding; Players = $query.Players; MaxPlayers = $query.MaxPlayers; Error = $query.Error }
        } else { $null }
        Save-GsmServerRecord -Record $rec
        Write-GsmStatusSample -HostName $rec.Host -Server $rec.Name -Status $d.Status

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
        Invoke-GsmServerAction -Name $toRecycle -Action Stop -ErrorAction Continue
        Invoke-GsmServerAction -Name $toRecycle -Action Start -StartedBy 'monitor' -ErrorAction Continue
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
