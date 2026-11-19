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
    PasswordSet       = $false
    GameVersion       = $null
    # Console commands to send once the server is ready (e.g. whitelist changes made while it
    # was stopped). Applied by the scheduler: Invoke-GsmPendingCommand.
    PendingCommands   = @()
}

function Get-GsmServerRecord {
    [CmdletBinding()]
    param([string]$Name)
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
            if ($null -eq $rec.Backup) {
                $rec.Backup = [pscustomobject]@{ IntervalMinutes = 0; Retention = 7 }
            }
            if ($rec.PSObject.Properties['Password']) {
                # Older versions kept the join password in plain text here. Only whether one is
                # set is needed (the game keeps it in its own config): drop it from the file.
                $rec.PasswordSet = [bool]$rec.Password
                $rec.PSObject.Properties.Remove('Password')
                Save-GsmServerRecord -Record $rec
                Write-GsmLog -Message "Wachtwoord van '$($rec.Name)' verwijderd uit het serverbestand (staat alleen nog in de gameconfig)" -HostName $rec.Host -Server $rec.Name -Action 'MigrateRecord' -Result 'Success'
            }
            $rec
        }
        catch {
            Write-GsmLog -Level ERROR -Message "Serverbestand '$($file.Name)' is ongeldig: $($_.Exception.Message)" -Action 'ReadServerRecord' -Result 'Failed'
        }
    }
}

function Save-GsmServerRecord {
    param([Parameter(Mandatory)]$Record)
    $file = Join-Path (Get-GsmPath -Name Servers) "$($Record.Name).json"
    $tmp = "$file.tmp"
    $Record | ConvertTo-Json -Depth 6 | Set-Content -Path $tmp -Encoding utf8
    Protect-GsmFile -Path $tmp
    Move-Item -Path $tmp -Destination $file -Force   # atomic replace: no half-written files
}

function Use-GsmLock {
    <#
    .SYNOPSIS
        Runs a script block while holding a named lock, shared by every runspace and process
        on this machine that uses the same configuration folder (web requests, the scheduler,
        a PowerShell window).
    #>
    # The script block runs in a child scope of this function, so this function's variables
    # would hide the caller's: they all start with 'lock' to keep them out of the way.
    param(
        [Parameter(Mandatory)][string]$LockName,
        [Parameter(Mandatory)][scriptblock]$LockScript,
        [int]$LockTimeoutSeconds = 30
    )
    # One lock name per config folder: two test runs or two installs never block each other.
    $lockHash = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes((Get-GsmConfigRoot) + '|' + $LockName))
    $lockMutex = [System.Threading.Mutex]::new($false, 'Global\gsm-' + [Convert]::ToHexString($lockHash, 0, 12))
    $lockOwned = $false
    try {
        try { $lockOwned = $lockMutex.WaitOne([TimeSpan]::FromSeconds($LockTimeoutSeconds)) }
        catch [System.Threading.AbandonedMutexException] { $lockOwned = $true }   # previous owner died: the lock is ours now
        if (-not $lockOwned) { throw "Kon '$LockName' niet vergrendelen binnen $LockTimeoutSeconds s (een andere actie is nog bezig)." }
        & $LockScript
    }
    finally {
        if ($lockOwned) { $lockMutex.ReleaseMutex() }
        $lockMutex.Dispose()
    }
}

function Update-GsmServerRecord {
    <#
    .SYNOPSIS
        Read-modify-write of one server record under its lock.
    .DESCRIPTION
        Reads the record fresh from disk, lets $Change modify it, and saves it. Use this
        instead of saving a record that was read earlier: long actions (stop, backup) and the
        monitor run at the same time, and saving an old copy would undo the other's changes
        (for example a stop being undone by the monitor). $Change may return $false to skip
        the save. Returns the saved record, or $null when the server no longer exists.
    .EXAMPLE
        Update-GsmServerRecord -Name mc -Change { param($r) $r.DesiredState = 'Stopped' }
    #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Change)
    # Distinct names: $Change runs in a child scope and must still see the caller's variables.
    $updateName = $Name
    $updateChange = $Change
    Use-GsmLock -LockName "server-$updateName" -LockScript {
        $updateRecord = Get-GsmServerRecord -Name $updateName
        if (-not $updateRecord) { return }
        $updateResult = & $updateChange $updateRecord
        if ($updateResult -is [bool] -and -not $updateResult) { return }
        Save-GsmServerRecord -Record $updateRecord
        $updateRecord
    }
}

function Set-GsmRecordField {
    # Sets a field on a record read from JSON, adding it when an older file does not have it.
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)][string]$Name, $Value)
    if ($Record -is [System.Collections.IDictionary]) { $Record[$Name] = $Value; return }
    if ($Record.PSObject.Properties[$Name]) { $Record.$Name = $Value }
    else { $Record | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}

function Remove-GsmServerRecord {
    # Internal: callers (Remove-GameServer, New-GameServer cleanup) already handle ShouldProcess.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Name)
    $file = Join-Path (Get-GsmPath -Name Servers) "$Name.json"
    if (Test-Path $file) { Remove-Item -Path $file -Force }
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
