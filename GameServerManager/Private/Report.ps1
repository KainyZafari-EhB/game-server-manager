function Get-GsmReportData {
    <#
    .SYNOPSIS
        Collects the numbers for one host and one day (pure: reads only local log files).
    .OUTPUTS
        One object per server: Server, Samples, UptimePercent, Crashes, Restarts, GaveUp,
        BackupsOk, BackupsFailed, plus the day's errors for the host.
    #>
    param([Parameter(Mandatory)][string]$HostName, [Parameter(Mandatory)][datetime]$Date)
    $dir = Get-GsmLogFolder -HostName $HostName
    $day = $Date.Date

    $samples = @()
    $statusFile = Join-Path $dir ('status-{0:yyyy-MM-dd}.jsonl' -f $day)
    if (Test-Path $statusFile) {
        $samples = @(Get-Content $statusFile | Where-Object { $_.Trim() } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { Write-Debug "Ongeldige regel overgeslagen" } })
    }
    $entries = @()
    $logFile = Join-Path $dir ('gsm-{0:yyyy-MM-dd}.jsonl' -f $day)
    if (Test-Path $logFile) {
        $entries = @(Get-Content $logFile | Where-Object { $_.Trim() } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { Write-Debug "Ongeldige regel overgeslagen" } })
    }

    $servers = @(@($samples | ForEach-Object server) + @($entries | Where-Object { $_.server } | ForEach-Object server) | Sort-Object -Unique)
    $rows = foreach ($s in $servers) {
        # Uptime counts only the samples where the server was supposed to run.
        $relevant = @($samples | Where-Object { $_.server -eq $s -and $_.status -notin 'Stopped', 'Unknown' })
        $up = @($relevant | Where-Object status -eq 'Healthy').Count
        $mine = @($entries | Where-Object server -eq $s)
        [pscustomobject]@{
            Server        = $s
            Samples       = $relevant.Count
            UptimePercent = if ($relevant.Count) { [math]::Round(100 * $up / $relevant.Count, 1) } else { $null }
            Crashes       = @($mine | Where-Object { $_.action -eq 'Monitor' -and $_.result -in 'Restarting', 'GaveUp' }).Count
            Restarts      = @($mine | Where-Object { $_.action -eq 'Monitor' -and $_.result -eq 'Restarting' }).Count
            GaveUp        = @($mine | Where-Object { $_.action -eq 'Monitor' -and $_.result -eq 'GaveUp' }).Count -gt 0
            BackupsOk     = @($mine | Where-Object { $_.action -eq 'Backup' -and $_.result -eq 'Success' }).Count
            BackupsFailed = @($mine | Where-Object { $_.action -eq 'Backup' -and $_.result -eq 'Failed' }).Count
        }
    }
    [pscustomobject]@{
        Host    = $HostName
        Date    = $day
        Servers = @($rows)
        Errors  = @($entries | Where-Object level -eq 'ERROR' | Sort-Object timestamp)
    }
}

function ConvertTo-GsmReportHtml {
    param([Parameter(Mandatory)]$Data)
    $enc = { param($v) [System.Net.WebUtility]::HtmlEncode("$v") }
    $rows = foreach ($r in $Data.Servers) {
        $uptime = if ($null -eq $r.UptimePercent) { '-' } else { "$($r.UptimePercent)%" }
        $bad = if ($r.GaveUp -or $r.BackupsFailed -gt 0) { ' class="bad"' } else { '' }
        "<tr$bad><td>$(& $enc $r.Server)</td><td>$uptime</td><td>$($r.Crashes)</td><td>$($r.Restarts)</td><td>$(if ($r.GaveUp) { 'ja' } else { 'nee' })</td><td>$($r.BackupsOk)</td><td>$($r.BackupsFailed)</td></tr>"
    }
    if (-not $rows) { $rows = '<tr><td colspan="7">Geen servers met activiteit op deze dag.</td></tr>' }
    $errors = foreach ($e in $Data.Errors) {
        "<li><span class=`"time`">$(& $enc ([datetime]$e.timestamp).ToString('HH:mm:ss'))</span> $(& $enc $e.server): $(& $enc $e.message)</li>"
    }
    $errorBlock = if ($errors) { "<ul class=`"errors`">$($errors -join '')</ul>" } else { '<p>Geen fouten.</p>' }
    $title = "Rapport $(& $enc $Data.Host) - $($Data.Date.ToString('yyyy-MM-dd'))"
    @"
<!doctype html>
<html lang="nl"><head><meta charset="utf-8"><title>$title</title>
<style>
body{font-family:system-ui,sans-serif;margin:2rem;color:#222}
table{border-collapse:collapse;margin:1rem 0}th,td{border:1px solid #ccc;padding:.4rem .8rem;text-align:left}
th{background:#f3f3f3}tr.bad td{background:#fde8e8}.errors li{color:#b00020}.time{color:#666;font-family:monospace}
</style></head><body>
<h1>$title</h1>
<p>Gegenereerd op $((Get-Date).ToString('yyyy-MM-dd HH:mm')). Uptime = aandeel van de monitorrondes waarin de server draaide en klaar was, terwijl hij moest draaien.</p>
<table><thead><tr><th>Server</th><th>Uptime</th><th>Crashes</th><th>Herstarts</th><th>Opgegeven</th><th>Back-ups ok</th><th>Back-ups mislukt</th></tr></thead>
<tbody>$($rows -join '')</tbody></table>
<h2>Fouten</h2>
$errorBlock
</body></html>
"@
}
