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
    Move-Item -Path $tmp -Destination $file -Force   # atomic replace: no half-written files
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
