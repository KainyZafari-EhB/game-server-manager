$script:GsmLogLevels = @{ DEBUG = 0; INFO = 1; WARNING = 2; ERROR = 3 }

function Get-GsmAuditUser {
    if ($script:GsmContext.AuditUser) { return $script:GsmContext.AuditUser }
    [Environment]::UserName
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

    $minLevel = (Get-GsmSetting).LogLevel
    if (-not $script:GsmLogLevels.ContainsKey($minLevel)) { $minLevel = 'INFO' }
    if ($script:GsmLogLevels[$Level] -lt $script:GsmLogLevels[$minLevel]) { return }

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
    $line = $entry | ConvertTo-Json -Compress
    $file = Join-Path (Get-GsmPath -Name Logs) ('gsm-{0:yyyy-MM-dd}.jsonl' -f $now)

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
