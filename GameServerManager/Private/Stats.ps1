# CPU/RAM measurements of servers (for the charts): reading docker stats, storing one sample per
# server per monitor round in logs/<host>/stats-<date>.jsonl, and reading them back. No Docker calls.

function ConvertFrom-GsmByteSize {
    # "728.4MiB", "1.5GB", "0B" -> bytes. $null when not a size.
    param([string]$Text)
    if ("$Text".Trim() -notmatch '^([\d.]+)\s*([KMGT]?i?B)$') { return $null }
    $units = @{ B = 1; KB = 1e3; MB = 1e6; GB = 1e9; TB = 1e12; KIB = 1KB; MIB = 1MB; GIB = 1GB; TIB = 1TB }
    [double]::Parse($Matches[1], [cultureinfo]::InvariantCulture) * $units[$Matches[2].ToUpperInvariant()]
}

function ConvertFrom-GsmDockerStat {
    <#
    .SYNOPSIS
        One "docker stats --format {{json .}}" line -> Container, CpuPercent, MemoryMB, MemoryLimitMB.
        CPU can be above 100 % (100 % = one full core). $null for a line that cannot be read.
    #>
    param([Parameter(Mandatory)][string]$Line)
    try { $j = $Line | ConvertFrom-Json } catch { return $null }
    if (-not ($j.PSObject.Properties['Name'] -and $j.PSObject.Properties['CPUPerc'] -and $j.PSObject.Properties['MemUsage'])) { return $null }
    $cpuText = "$($j.CPUPerc)".TrimEnd('%').Trim()
    $cpu = 0.0
    if (-not [double]::TryParse($cpuText, [Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$cpu)) { return $null }
    $used, $limit = "$($j.MemUsage)" -split '/', 2
    $usedBytes = ConvertFrom-GsmByteSize $used
    if ($null -eq $usedBytes) { return $null }
    $limitBytes = ConvertFrom-GsmByteSize $limit
    [pscustomobject]@{
        Container     = $j.Name
        CpuPercent    = [math]::Round($cpu, 1)
        MemoryMB      = [math]::Round($usedBytes / 1MB, 1)
        MemoryLimitMB = if ($null -ne $limitBytes) { [math]::Round($limitBytes / 1MB) } else { $null }
    }
}

function Write-GsmStatsSample {
    # Appends one measurement per server to logs/<host>/stats-<date>.jsonl.
    param([Parameter(Mandatory)][string]$HostName, [Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)]$Stat, [datetime]$Now = (Get-Date))
    $dir = Get-GsmLogFolder -HostName $HostName
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $line = [ordered]@{ timestamp = $Now.ToString('o'); server = $Server; cpu = $Stat.CpuPercent; mem = $Stat.MemoryMB; limit = $Stat.MemoryLimitMB } | ConvertTo-Json -Compress
    $file = Join-Path $dir ('stats-{0:yyyy-MM-dd}.jsonl' -f $Now)
    try { [System.IO.File]::AppendAllText($file, $line + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false)) }
    catch { Write-Debug "Meting niet geschreven: $($_.Exception.Message)" }
}

function Read-GsmStatsSample {
    # The stored measurements of one server since a moment, oldest first.
    param([Parameter(Mandatory)][string]$HostName, [Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][datetime]$Since)
    $dir = Get-GsmLogFolder -HostName $HostName
    if (-not (Test-Path $dir)) { return }
    $files = Get-ChildItem -Path $dir -Filter 'stats-*.jsonl' -File |
        Where-Object { $_.BaseName.Substring(6) -ge $Since.ToString('yyyy-MM-dd') } | Sort-Object Name
    foreach ($f in $files) {
        foreach ($line in [System.IO.File]::ReadAllLines($f.FullName)) {
            if (-not $line.Trim()) { continue }
            $s = try { $line | ConvertFrom-Json } catch { $null }
            if (-not $s -or $s.server -ne $Server) { continue }
            $t = [datetime]$s.timestamp
            if ($t -lt $Since) { continue }
            [pscustomobject]@{ PSTypeName = 'Gsm.StatsSample'; Time = $t; CpuPercent = [double]$s.cpu; MemoryMB = [double]$s.mem; MemoryLimitMB = $s.limit }
        }
    }
}
