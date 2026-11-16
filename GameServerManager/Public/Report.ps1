function New-GsmReport {
    <#
    .SYNOPSIS
        Writes the daily HTML report per host: uptime, crashes, restarts and backup results.
    .DESCRIPTION
        Saved as reports/<host>/report-<date>.html in the configuration folder.
        The scheduler makes yesterday's report automatically once per day.
    .EXAMPLE
        New-GsmReport -Date (Get-Date).AddDays(-1)
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string[]]$HostName,
        [datetime]$Date = (Get-Date).Date
    )
    $hosts = if ($HostName) { $HostName } else { @(Get-GsmHost | ForEach-Object Name) }
    foreach ($h in $hosts) {
        $data = Get-GsmReportData -HostName $h -Date $Date
        $dir = Join-Path (Get-GsmPath -Name Reports) $h
        $file = Join-Path $dir ('report-{0:yyyy-MM-dd}.html' -f $Date)
        if (-not $PSCmdlet.ShouldProcess($file, 'Rapport schrijven')) { continue }
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        ConvertTo-GsmReportHtml -Data $data | Set-Content -Path $file -Encoding utf8
        Write-GsmLog -Message "Rapport voor $($Date.ToString('yyyy-MM-dd')) gemaakt" -HostName $h -Action 'Report' -Result 'Success'
        Get-Item $file
    }
}

function Get-GsmReport {
    <#
    .SYNOPSIS
        Lists the generated reports, newest first.
    #>
    [CmdletBinding()]
    param([string]$HostName)
    $root = Get-GsmPath -Name Reports
    if (-not (Test-Path $root)) { return }
    Get-ChildItem -Path $root -Filter 'report-*.html' -File -Recurse |
        Where-Object { -not $HostName -or $_.Directory.Name -eq $HostName } |
        ForEach-Object {
            [pscustomobject]@{
                PSTypeName = 'Gsm.Report'
                Host       = $_.Directory.Name
                Date       = [datetime]::ParseExact($_.BaseName.Substring(7), 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
                Path       = $_.FullName
            }
        } | Sort-Object Date, Host -Descending
}
