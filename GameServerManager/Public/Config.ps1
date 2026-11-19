function Initialize-GsmConfig {
    <#
    .SYNOPSIS
        Creates the configuration folder (outside the repository) on first use.
    .DESCRIPTION
        Never overwrites existing files. Returns the configuration root path.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $root = Get-GsmConfigRoot
    foreach ($dir in $root, (Join-Path $root 'servers'), (Join-Path $root 'logs'), (Join-Path $root 'profiles'), (Join-Path $root 'reports')) {
        if (-not (Test-Path $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }
    # Only this user may read the config (password hashes, session secret): 700 on Linux/macOS.
    Protect-GsmFile -Path $root -Directory

    $settingsFile = Join-Path $root 'settings.json'
    if (-not (Test-Path $settingsFile)) {
        $script:DefaultSettings | ConvertTo-Json -Depth 5 | Set-Content -Path $settingsFile -Encoding utf8
    }

    $hostsFile = Join-Path $root 'hosts.csv'
    if (-not (Test-Path $hostsFile)) {
        [pscustomobject]@{ Name = 'local'; Address = 'localhost'; Transport = 'Local'; User = ''; Port = ''; KeyFile = '' } |
            Export-Csv -Path $hostsFile -Encoding utf8
    }

    $root
}

function Get-GsmSetting {
    <#
    .SYNOPSIS
        Returns the settings as a hashtable, with defaults filled in for missing keys.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $file = Get-GsmPath -Name Settings
    try {
        $settings = Get-Content -Path $file -Raw | ConvertFrom-Json -AsHashtable
    }
    catch {
        throw "Instellingenbestand '$file' is ongeldig: $($_.Exception.Message)"
    }
    if ($null -eq $settings) { $settings = @{} }

    # Deep copy the defaults so callers can never mutate them.
    $defaults = $script:DefaultSettings | ConvertTo-Json -Depth 5 | ConvertFrom-Json -AsHashtable
    Merge-GsmHashtable -Target $settings -Defaults $defaults
}

function Set-GsmAuditUser {
    <#
    .SYNOPSIS
        Sets which user is recorded in the audit trail (used by the web interface after login).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$UserName)

    if ($PSCmdlet.ShouldProcess($UserName, 'Set audit user')) {
        $script:GsmContext.AuditUser = if ($UserName) { $UserName } else { $null }
    }
}
