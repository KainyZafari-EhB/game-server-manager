# One JSON file per server in <config>/servers. This is the source of truth for
# which servers exist, where they live and what state the user wants them in.

function Get-GsmContainerName { param([string]$Name) "gsm-$Name" }
function Get-GsmVolumeName { param([string]$Name) "gsm-$Name-data" }

# Fields added in later versions get these defaults when an older server file is read.
$script:ServerRecordDefaults = [ordered]@{
    AutosaveMinutes   = 0
    Backup            = $null
    RestartAttempts   = @()
    RecoveryFailed    = $false
    LastRecoveredAt   = $null
    LastStartedBy     = $null
    LastSaveAt        = $null
    LastBackup        = $null
    LastMonitorStatus = $null
    ReadyForStart     = $null
    LoginTokenSet     = $false
    Cheats            = $false
    QueryFailures     = 0
    Image             = $null
    LastUpdate        = $null
    UpdateCheck       = $null
    OutputReadUntil   = $null   # Docker timestamp of the last output line the monitor looked at
    OutputAlerts      = $null   # per kind of warning: LastLogged, Suppressed
    LastQuery         = $null
    PasswordSet       = $false
    DesiredStateChangedAt = $null   # when the user last started/stopped it; the monitor leaves newer changes alone
}

# Never written to disk. Older versions stored the game server password here in plain text;
# it is dropped the next time such a file is saved. The game keeps it in its own config file
# (PasswordFile) or in the container's environment (PasswordEnv).
$script:ServerRecordSecretFields = @('Password')

function Get-GsmServerRecord {
    [CmdletBinding()]
    param([string]$Name)
    # The name becomes a file path: anything that is not a valid server name cannot exist.
    if ($Name -and -not (Test-GsmServerName $Name)) { return }
    $dir = Get-GsmPath -Name Servers
    $files = if ($Name) {
        $f = Join-Path $dir "$Name.json"
        if (Test-Path $f) { Get-Item $f } else { @() }
    }
    else {
        Get-ChildItem -Path $dir -Filter '*.json' -File
    }
    foreach ($file in $files) {
        try {
            $rec = Get-Content -Path $file.FullName -Raw | ConvertFrom-Json
            foreach ($key in $script:ServerRecordDefaults.Keys) {
                if (-not $rec.PSObject.Properties[$key]) {
                    $rec | Add-Member -NotePropertyName $key -NotePropertyValue $script:ServerRecordDefaults[$key]
                }
            }
            if ($rec.PSObject.Properties['Password'] -and $rec.Password) { $rec.PasswordSet = $true }
            if ($null -eq $rec.Backup) {
                $rec.Backup = [pscustomobject]@{ IntervalMinutes = 0; Retention = 7 }
            }
            $rec
        }
        catch {
            Write-GsmLog -Level ERROR -Message "Serverbestand '$($file.Name)' is ongeldig: $($_.Exception.Message)" -Action 'ReadServerRecord' -Result 'Failed'
        }
    }
}

function Save-GsmServerRecord {
    <#
    .SYNOPSIS
        Writes a whole record. Only for new records or while holding the server's lock
        (Enter-GsmLock "server-<name>"); to change fields of an existing record use Update-GsmServerRecord.
    #>
    param([Parameter(Mandatory)]$Record)
    if (-not (Test-GsmServerName "$($Record.Name)")) { throw "Ongeldige servernaam '$($Record.Name)'." }
    foreach ($field in $script:ServerRecordSecretFields) {
        if ($Record -is [System.Collections.IDictionary]) {
            if ($Record.Contains($field)) { $Record.Remove($field) }
        }
        elseif ($Record.PSObject.Properties[$field]) {
            $Record.PSObject.Properties.Remove($field)
        }
    }
    $file = Join-Path (Get-GsmPath -Name Servers) "$($Record.Name).json"
    $tmp = "$file.tmp"
    $Record | ConvertTo-Json -Depth 6 | Set-Content -Path $tmp -Encoding utf8
    Move-Item -Path $tmp -Destination $file -Force   # atomic replace: no half-written files
}

function Update-GsmServerRecord {
    <#
    .SYNOPSIS
        Changes only the given fields of a server record, under the server's lock.
    .DESCRIPTION
        Re-reads the record from disk inside the lock, so changes made meanwhile by others
        (the user stopping the server while the monitor runs, for example) are kept.
        Returns the updated record, or nothing when the server was removed meanwhile
        (the record is then NOT recreated).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][hashtable]$Property)
    $lock = Enter-GsmLock -Name "server-$Name"
    try {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { return }
        foreach ($key in $Property.Keys) {
            $rec | Add-Member -NotePropertyName $key -NotePropertyValue $Property[$key] -Force
        }
        Save-GsmServerRecord -Record $rec
        $rec
    }
    finally { $lock.Dispose() }
}

function Set-GsmServerRecord {
    <#
    .SYNOPSIS
        Replaces a whole existing record under the server's lock (e.g. Move-GameServer putting back
        the original). Does nothing when the server was removed meanwhile.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)]$Record)
    $lock = Enter-GsmLock -Name "server-$($Record.Name)"
    try {
        if (Get-GsmServerRecord -Name $Record.Name) { Save-GsmServerRecord -Record $Record }
    }
    finally { $lock.Dispose() }
}

function Remove-GsmServerRecord {
    # Internal: callers (Remove-GameServer, New-GameServer cleanup) already handle ShouldProcess.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Name)
    if (-not (Test-GsmServerName $Name)) { throw "Ongeldige servernaam '$Name'." }
    $lock = Enter-GsmLock -Name "server-$Name"
    try {
        $file = Join-Path (Get-GsmPath -Name Servers) "$Name.json"
        if (Test-Path $file) { Remove-Item -Path $file -Force }
    }
    finally { $lock.Dispose() }
}

function Get-GsmServerStatus {
    <#
    .SYNOPSIS
        Maps desired state + container state to a status: Running, Stopped, Crashed,
        Recovered, Missing or Unknown.
    #>
    param(
        [Parameter(Mandatory)]$Record,
        $Container,          # from HostScript.ContainerState, $null when not found
        [bool]$HostReachable = $true
    )
    if (-not $HostReachable) { return 'Unknown' }
    if ($null -eq $Container) { return 'Missing' }
    if ($Container.Running) {
        if ($Record.PSObject.Properties['LastStartedBy'] -and $Record.LastStartedBy -eq 'monitor') {
            return 'Recovered'
        }
        return 'Running'
    }
    if ($Record.DesiredState -eq 'Running') { return 'Crashed' }
    'Stopped'
}
