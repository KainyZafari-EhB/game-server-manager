# One JSON file per server in <config>/servers. This is the source of truth for
# which servers exist, where they live and what state the user wants them in.

function Get-GsmContainerName { param([string]$Name) "gsm-$Name" }
function Get-GsmVolumeName { param([string]$Name) "gsm-$Name-data" }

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
            Get-Content -Path $file.FullName -Raw | ConvertFrom-Json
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
        if ($Record.PSObject.Properties['LastRecoveredAt'] -and $Record.LastRecoveredAt -and
            $Record.PSObject.Properties['LastStartedBy'] -and $Record.LastStartedBy -eq 'monitor') {
            return 'Recovered'
        }
        return 'Running'
    }
    if ($Record.DesiredState -eq 'Running') { return 'Crashed' }
    'Stopped'
}
