# Configuration lives OUTSIDE the repository:
#   $env:GSM_HOME, otherwise %APPDATA%\GameServerManager (Windows)
#   or $XDG_CONFIG_HOME/gameservermanager (~/.config/gameservermanager) elsewhere.

$script:DefaultSettings = [ordered]@{
    LogLevel                   = 'INFO'
    LogRetentionDays           = 14
    StopTimeoutSeconds         = 60
    StopWaitForReadySeconds    = 120
    PortSearchRange            = 50
    HealthCheckIntervalSeconds = 60
    StartupTimeoutSeconds      = 300
    Restart                    = [ordered]@{ MaxAttempts = 3; WindowMinutes = 30 }
    # Https: serve the web interface over HTTPS (a self-signed certificate unless CertificateFile
    # points to a .pfx/.pem). LoginMaxAttempts failed logins lock that user name for LoginLockoutMinutes.
    Web                        = [ordered]@{ Address = 'localhost'; Port = 8080; Https = $false; CertificateFile = ''
                                             LoginMaxAttempts = 5; LoginLockoutMinutes = 15 }
    # Backups are kept per host in this Docker volume; HelperImage runs tar.
    Backup                     = [ordered]@{ Volume = 'gsm-backups'; HelperImage = 'alpine:3.20' }
    Ssh                        = [ordered]@{ Options = [ordered]@{} }
}

function Get-GsmConfigRoot {
    if ($env:GSM_HOME) { return $env:GSM_HOME }
    if ($IsWindows) { return Join-Path $env:APPDATA 'GameServerManager' }
    $base = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }
    Join-Path $base 'gameservermanager'
}

function Get-GsmPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Root', 'Settings', 'Hosts', 'Servers', 'Logs', 'Profiles', 'Reports', 'Users', 'LoginAttempts', 'WebSecret')]
        [string]$Name
    )
    $root = Get-GsmConfigRoot
    if (-not (Test-Path (Join-Path $root 'settings.json'))) {
        Initialize-GsmConfig | Out-Null
    }
    switch ($Name) {
        'Root'     { $root }
        'Settings' { Join-Path $root 'settings.json' }
        'Hosts'    { Join-Path $root 'hosts.csv' }
        'Servers'  { Join-Path $root 'servers' }
        'Logs'     { Join-Path $root 'logs' }
        'Profiles' { Join-Path $root 'profiles' }
        'Reports'  { Join-Path $root 'reports' }
        'Users'    { Join-Path $root 'users.json' }
        'LoginAttempts' { Join-Path $root 'login-attempts.json' }
        'WebSecret'     { Join-Path $root 'web-secret.txt' }
    }
}

# Recursively fills in keys missing from $Target with values from $Defaults.
function Merge-GsmHashtable {
    param([System.Collections.IDictionary]$Target, [System.Collections.IDictionary]$Defaults)
    foreach ($key in $Defaults.Keys) {
        if (-not $Target.Contains($key)) {
            $Target[$key] = $Defaults[$key]
        }
        elseif ($Target[$key] -is [System.Collections.IDictionary] -and $Defaults[$key] -is [System.Collections.IDictionary]) {
            $null = Merge-GsmHashtable -Target $Target[$key] -Defaults $Defaults[$key]
        }
    }
    $Target
}

function Protect-GsmFile {
    <#
    .SYNOPSIS
        Makes a file (or with -Directory a folder) readable by the current user only.
    .DESCRIPTION
        The config folder holds password hashes, the web session secret and server settings.
        On Linux/macOS new files are world-readable by default (umask 022), so they are set to
        600 (folders 700). On Windows the folder sits in the user's own %APPDATA%, which is
        already private, so nothing changes there.
    #>
    param([Parameter(Mandatory)][string]$Path, [switch]$Directory)
    if ($IsWindows -or -not (Test-Path -LiteralPath $Path)) { return }
    $mode = if ($Directory) { [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute' } else { [System.IO.UnixFileMode]'UserRead, UserWrite' }
    try { [System.IO.File]::SetUnixFileMode($Path, $mode) }
    catch { Write-Debug "Rechten van '$Path' niet aangepast: $($_.Exception.Message)" }
}
