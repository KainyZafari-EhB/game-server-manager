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
    # Steam query (games with a Query in their profile): Unresponsive after WarnAfter unanswered
    # rounds in a row, restart after RestartAfter (0 = never restart).
    Query                      = [ordered]@{ WarnAfter = 2; RestartAfter = 5; TimeoutMilliseconds = 2000 }
    # Https: $true = self-signed certificate, or set CertificatePath (+ CertificateKeyPath for PEM).
    Web                        = [ordered]@{ Address = 'localhost'; Port = 8765; Https = $false; CertificatePath = ''; CertificateKeyPath = '' }
    # Backups are kept per host in this Docker volume; HelperImage runs tar.
    Backup                     = [ordered]@{ Volume = 'gsm-backups'; HelperImage = 'alpine:3.20' }
    Ssh                        = [ordered]@{ Options = [ordered]@{} }
    # Discord webhook for messages about crashes, restarts, failed backups (Set-GsmNotification).
    Notifications              = [ordered]@{ DiscordWebhookUrl = ''; Events = @('Monitor/Restarting', 'Monitor/GaveUp', 'Monitor/Recovered', 'Monitor/Unresponsive', 'Monitor/Missing', 'Monitor/Unknown', 'Backup/Failed', 'CopyBackup/Failed', 'Move/Success', 'Move/Failed', 'Autosave/Failed', 'Update/Available', 'Update/Success', 'Update/Failed', 'Update/RolledBack', 'Output/Warning', 'Output/Error') }
    # After a server has (re)started and is ready, the monitor checks for a newer version (Test-GameServerUpdate).
    UpdateCheck                = [ordered]@{ OnStart = $true }
    # Warnings the game server prints itself (profile key OutputAlerts): logged at most once per RepeatMinutes per kind.
    OutputAlerts               = [ordered]@{ Enabled = $true; RepeatMinutes = 15 }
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
        [ValidateSet('Root', 'Settings', 'Hosts', 'Servers', 'Logs', 'Profiles', 'Reports', 'Users')]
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
