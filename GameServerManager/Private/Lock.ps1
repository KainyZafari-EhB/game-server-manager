# Cross-process and cross-runspace locks: the web interface's request threads, its scheduler
# timer and a PowerShell prompt can all change the same server file at the same time.
# A lock is a file in <config>/locks opened exclusively (FileShare.None); the OS releases it
# when the handle is closed, also when the process dies, so a crash never leaves a stale lock.
# Locks are not re-entrant: never take the same lock twice in one call chain.

function Enter-GsmLock {
    <#
    .SYNOPSIS
        Takes a named lock and returns its handle; release it with .Dispose() in a finally block.
    .EXAMPLE
        $lock = Enter-GsmLock -Name 'server-survival'
        try { ... } finally { $lock.Dispose() }
    #>
    [OutputType([System.IO.FileStream])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[a-z0-9-]+$')][string]$Name,
        [int]$TimeoutSeconds = 30
    )
    $dir = Join-Path (Get-GsmPath -Name Root) 'locks'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $file = Join-Path $dir "$Name.lock"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            return [System.IO.File]::Open($file, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        }
        catch [System.IO.IOException] {
            if ($sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                throw "Kon de vergrendeling '$Name' niet krijgen binnen $TimeoutSeconds s (een andere actie is nog bezig)."
            }
            Start-Sleep -Milliseconds 50
        }
    }
}
