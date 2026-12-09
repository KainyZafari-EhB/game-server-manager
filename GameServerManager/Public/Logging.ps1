function Get-GsmLog {
    <#
    .SYNOPSIS
        Reads structured log entries (all hosts, or one host with -HostName), newest first.
    .EXAMPLE
        Get-GsmLog -Level ERROR -Since (Get-Date).AddDays(-1)
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('DEBUG', 'INFO', 'WARNING', 'ERROR')]
        [string]$Level,
        [string]$Server,
        [string]$HostName,
        [datetime]$Since = (Get-Date).Date,
        [int]$First = 500
    )

    # With -HostName only that host's folder is read; otherwise all hosts.
    $root = if ($HostName) { Get-GsmLogFolder -HostName $HostName } else { Get-GsmPath -Name Logs }
    if (-not (Test-Path $root)) { return }
    $files = Get-ChildItem -Path $root -Filter 'gsm-*.jsonl' -File -Recurse |
        Where-Object { $_.LastWriteTime -ge $Since.Date } |
        Sort-Object Name -Descending

    $entries = foreach ($file in $files) {
        foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
            if (-not $line.Trim()) { continue }
            try { $line | ConvertFrom-Json } catch { Write-Debug "Ongeldige logregel overgeslagen in $($file.Name)" }
        }
    }

    $minRank = if ($Level) { $script:GsmLogLevels[$Level] } else { 0 }
    $entries |
        Where-Object {
            ([datetime]$_.timestamp) -ge $Since -and
            $script:GsmLogLevels[$_.level] -ge $minRank -and
            (-not $Server -or $_.server -eq $Server) -and
            (-not $HostName -or $_.host -eq $HostName)
        } |
        Sort-Object { [datetime]$_.timestamp } -Descending |
        Select-Object -First $First
}

function Invoke-GsmLogRotation {
    <#
    .SYNOPSIS
        Deletes log files older than LogRetentionDays, in every host folder.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $days = (Get-GsmSetting).LogRetentionDays
    $cutoff = (Get-Date).Date.AddDays(-$days)
    Get-ChildItem -Path (Get-GsmPath -Name Logs) -Include 'gsm-*.jsonl', 'status-*.jsonl', 'stats-*.jsonl' -File -Recurse |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object {
            if ($PSCmdlet.ShouldProcess($_.Name, 'Remove old log file')) {
                Remove-Item -Path $_.FullName -Force
            }
        }
}
