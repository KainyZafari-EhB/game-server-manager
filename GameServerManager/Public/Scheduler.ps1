$script:LastLogRotation = [datetime]::MinValue
$script:LastReportDay = [datetime]::MinValue

function Invoke-GsmScheduledTask {
    <#
    .SYNOPSIS
        One scheduler round: monitor + queued console commands + autosaves + scheduled backups +
        daily log rotation and report.
    .DESCRIPTION
        Autosaves and scheduled backups only run for servers the monitor found healthy.
        Intervals come from each server (AutosaveMinutes, Backup.IntervalMinutes).
        Errors are logged and never stop the round. Call this every minute or so:
        Start-GsmScheduler does that, and the web interface will too.
    #>
    [CmdletBinding()]
    param([datetime]$Now = (Get-Date))

    $summary = [ordered]@{ Time = $Now; Servers = 0; Restarted = 0; Saved = 0; BackedUp = 0; Commands = 0; Errors = 0 }

    try {
        $monitor = @(Invoke-GameServerMonitor)
        $summary.Servers = $monitor.Count
        $summary.Restarted = @($monitor | Where-Object Action -eq 'Restart').Count
    }
    catch {
        $summary.Errors++
        Write-GsmLog -Level ERROR -Message "Monitorronde mislukt: $($_.Exception.Message)" -Action 'Scheduler' -Result 'Failed'
    }

    foreach ($rec in @(Get-GsmServerRecord | Where-Object LastMonitorStatus -eq 'Healthy')) {
        $gameProfile = Get-GameProfile -Id $rec.Game

        # Changes made while the server was not ready (e.g. whitelist): send them now.
        if (@(@($rec.PendingCommands) | Where-Object { $_ }).Count) {
            try { $summary.Commands += Invoke-GsmPendingCommand -Name $rec.Name }
            catch { $summary.Errors++; Write-GsmLog -Level ERROR -Message "Wachtende commando's voor '$($rec.Name)' mislukt: $($_.Exception.Message)" -HostName $rec.Host -Server $rec.Name -Action 'Whitelist' -Result 'Failed' }
        }

        if ((Get-GsmProfileCommand -GameProfile $gameProfile -Key 'Save') -and
            (Test-GsmTaskDue -Last $rec.LastSaveAt -Since $rec.CreatedAt -IntervalMinutes $rec.AutosaveMinutes -Now $Now)) {
            try { Save-GameServer -Name $rec.Name; $summary.Saved++ }
            catch { $summary.Errors++; Write-GsmLog -Level ERROR -Message "Autosave van '$($rec.Name)' mislukt: $($_.Exception.Message)" -HostName $rec.Host -Server $rec.Name -Action 'Autosave' -Result 'Failed' }
        }

        $lastBackup = if ($rec.LastBackup) { $rec.LastBackup.At } else { $null }
        if (Test-GsmTaskDue -Last $lastBackup -Since $rec.CreatedAt -IntervalMinutes $rec.Backup.IntervalMinutes -Now $Now) {
            # Backup-GameServer logs its own errors.
            try { Backup-GameServer -Name $rec.Name -Label 'scheduled' | Out-Null; $summary.BackedUp++ }
            catch { $summary.Errors++ }
        }
    }

    if ($script:LastLogRotation.Date -lt $Now.Date) {
        try { Invoke-GsmLogRotation; $script:LastLogRotation = $Now }
        catch { $summary.Errors++; Write-GsmLog -Level WARNING -Message "Logrotatie mislukt: $($_.Exception.Message)" -Action 'LogRotation' -Result 'Failed' }
    }

    # Once per day: the report of the previous day for every host.
    if ($script:LastReportDay -lt $Now.Date) {
        try {
            # Only hosts that do not have yesterday's report yet (the scheduler may restart during the day).
            $yesterday = $Now.Date.AddDays(-1)
            $done = @(Get-GsmReport | Where-Object { $_.Date -eq $yesterday } | ForEach-Object Host)
            $missing = @(Get-GsmHost | ForEach-Object Name | Where-Object { $_ -notin $done })
            if ($missing) { New-GsmReport -HostName $missing -Date $yesterday | Out-Null }
            $script:LastReportDay = $Now.Date
        }
        catch { $summary.Errors++; Write-GsmLog -Level ERROR -Message "Dagrapport maken mislukt: $($_.Exception.Message)" -Action 'Report' -Result 'Failed' }
    }

    [pscustomobject]$summary
}

function Start-GsmScheduler {
    <#
    .SYNOPSIS
        Runs Invoke-GsmScheduledTask in a loop (stop with Ctrl+C).
    .DESCRIPTION
        For running the tool without the web interface. Scheduled actions appear in the
        audit trail as user 'scheduler'.
    .EXAMPLE
        Start-GsmScheduler -IntervalSeconds 60
    #>
    # Long-running loop, not a one-off change: each action it triggers handles its own logging.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [CmdletBinding()]
    param([ValidateRange(5, 3600)][int]$IntervalSeconds)

    if (-not $IntervalSeconds) { $IntervalSeconds = (Get-GsmSetting).HealthCheckIntervalSeconds }
    $previousUser = $script:GsmContext.AuditUser
    Set-GsmAuditUser -UserName 'scheduler'
    Write-GsmLog -Message "Scheduler gestart (elke $IntervalSeconds s)" -Action 'Scheduler' -Result 'Started'
    try {
        while ($true) {
            $round = Invoke-GsmScheduledTask
            Write-Verbose ("{0:HH:mm:ss} servers={1} herstart={2} saves={3} back-ups={4} fouten={5}" -f $round.Time, $round.Servers, $round.Restarted, $round.Saved, $round.BackedUp, $round.Errors)
            Start-Sleep -Seconds $IntervalSeconds
        }
    }
    finally {
        Write-GsmLog -Message 'Scheduler gestopt' -Action 'Scheduler' -Result 'Stopped'
        $script:GsmContext.AuditUser = $previousUser
    }
}
