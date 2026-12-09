$script:GsmLogLevels = @{ DEBUG = 0; INFO = 1; WARNING = 2; ERROR = 3 }

function Get-GsmAuditUser {
    if ($script:GsmContext.AuditUser) { return $script:GsmContext.AuditUser }
    [Environment]::UserName
}

function Get-GsmLogFolder {
    param([string]$HostName)
    # Host names are validated when added, but keep the path safe regardless.
    $folder = if ($HostName -and $HostName -match '^[A-Za-z0-9_-]+$') { $HostName } else { '_control' }
    Join-Path (Get-GsmPath -Name Logs) $folder
}

function Write-GsmLog {
    <#
    .SYNOPSIS
        Writes one structured JSON line to today's log file (also the audit trail).
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('DEBUG', 'INFO', 'WARNING', 'ERROR')]
        [string]$Level = 'INFO',
        [Parameter(Mandatory)][string]$Message,
        [string]$HostName,
        [string]$Server,
        [string]$Action,
        [string]$Result
    )

    $settings = Get-GsmSetting
    $minLevel = $settings.LogLevel
    if (-not $script:GsmLogLevels.ContainsKey($minLevel)) { $minLevel = 'INFO' }

    $now = Get-Date
    $entry = [ordered]@{
        timestamp = $now.ToString('o')
        level     = $Level
        user      = Get-GsmAuditUser
        host      = $HostName
        server    = $Server
        action    = $Action
        result    = $Result
        message   = $Message
    }
    # Discord, also for events below the log level (e.g. 'weer online' while only warnings are logged).
    Invoke-GsmNotification -Entry ([pscustomobject]$entry) -Settings $settings
    if ($script:GsmLogLevels[$Level] -lt $script:GsmLogLevels[$minLevel]) { return }

    $line = $entry | ConvertTo-Json -Compress
    # One folder per host (logs/<host>/), with its own daily files and rotation.
    $dir = Get-GsmLogFolder -HostName $HostName
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $file = Join-Path $dir ('gsm-{0:yyyy-MM-dd}.jsonl' -f $now)

    # Several runspaces (web routes, scheduled tasks) may log at once: retry on a locked file.
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        try {
            [System.IO.File]::AppendAllText($file, $line + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
            break
        }
        catch [System.IO.IOException] {
            if ($attempt -eq 5) { Write-Warning "Kon niet naar logbestand schrijven: $($_.Exception.Message)" }
            Start-Sleep -Milliseconds (20 * $attempt)
        }
    }

    switch ($Level) {
        'WARNING' { Write-Warning $Message }
        'DEBUG'   { Write-Debug $Message }
        default   { Write-Verbose $Message }
    }
}

function Write-GsmStatusSample {
    <#
    .SYNOPSIS
        Appends one status sample per server (written every monitor round); used for uptime in reports.
    #>
    param([Parameter(Mandatory)][string]$HostName, [Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][string]$Status, [datetime]$Now = (Get-Date))
    $dir = Get-GsmLogFolder -HostName $HostName
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $line = [ordered]@{ timestamp = $Now.ToString('o'); server = $Server; status = $Status } | ConvertTo-Json -Compress
    $file = Join-Path $dir ('status-{0:yyyy-MM-dd}.jsonl' -f $Now)
    try { [System.IO.File]::AppendAllText($file, $line + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false)) }
    catch { Write-Debug "Statusmeting niet geschreven: $($_.Exception.Message)" }
}
