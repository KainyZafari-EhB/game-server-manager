# Pure helpers for backups (no Docker calls), so the rules are easy to unit test.

$script:BackupNamePattern = '^(?<server>[a-z0-9][a-z0-9-]*?)-(?<ts>\d{8}-\d{6})(-(?<label>[a-z0-9-]+))?\.tar\.gz$'

function Get-GsmBackupFileName {
    param([Parameter(Mandatory)][string]$Server, [string]$Label, [datetime]$Now = (Get-Date))
    $name = '{0}-{1:yyyyMMdd-HHmmss}' -f $Server, $Now
    if ($Label) { $name += "-$Label" }
    "$name.tar.gz"
}

function Test-GsmBackupFileName {
    param([string]$Name)
    $Name -cmatch $script:BackupNamePattern
}

function ConvertFrom-GsmBackupListing {
    <#
    .SYNOPSIS
        Turns "<file> <bytes>" lines into backup objects, newest first.
    #>
    param([Parameter(Mandatory)][string]$Server, [string[]]$Lines = @())
    $items = foreach ($line in $Lines) {
        $file, $size = "$line".Trim() -split ' ', 2
        if (-not ($file -cmatch $script:BackupNamePattern)) { continue }
        if ($Matches.server -ne $Server) { continue }
        $label = if ($Matches.ContainsKey('label')) { $Matches.label } else { $null }
        [pscustomobject]@{
            PSTypeName = 'Gsm.Backup'
            Server     = $Server
            Name       = $file
            CreatedAt  = [datetime]::ParseExact($Matches.ts, 'yyyyMMdd-HHmmss', [cultureinfo]::InvariantCulture)
            Label      = $label
            # Two decimals: a fresh Unturned world is ~17 KB and would otherwise show as "0 MB".
            SizeMB     = [math]::Round([long]$size / 1MB, 2)
        }
    }
    @($items | Sort-Object CreatedAt, Name -Descending)
}

function Select-GsmBackupToPrune {
    <#
    .SYNOPSIS
        Returns the backups that fall outside the retention (keeps the newest $Retention).
    #>
    param([object[]]$Backups = @(), [Parameter(Mandatory)][int]$Retention)
    @($Backups | Sort-Object CreatedAt, Name -Descending | Select-Object -Skip ([math]::Max($Retention, 1)))
}

function Get-GsmBackupPath {
    param([Parameter(Mandatory)]$GameProfile)
    if ($GameProfile.PSObject.Properties['BackupPaths'] -and $GameProfile.BackupPaths) {
        return , [string[]]@($GameProfile.BackupPaths)
    }
    , [string[]]@('.')   # whole data volume
}

function Copy-GsmBackupFile {
    <#
    .SYNOPSIS
        Copies one back-up file of a server from one host's back-up volume to another's, in chunks
        through the control node, and checks it with SHA-256 on arrival.
    .OUTPUTS
        SizeBytes and Sha256 of the copy.
    #>
    param(
        [Parameter(Mandatory)][string]$Server,
        [Parameter(Mandatory)][string]$FileName,
        [Parameter(Mandatory)][string]$FromHost,
        [Parameter(Mandatory)][string]$ToHost,
        [ValidateRange(1, 64)][int]$ChunkMB = 8
    )
    if (-not (Test-GsmBackupFileName $FileName)) { throw "Ongeldige back-upnaam '$FileName'." }
    if ($FromHost -eq $ToHost) { throw "Bron en bestemming zijn dezelfde host ('$ToHost')." }
    $cfg = (Get-GsmSetting).Backup
    $source = Get-GsmHost -Name $FromHost
    $target = Get-GsmHost -Name $ToHost
    $info = Invoke-GsmOnSingleHost -GsmHost $source -ScriptBlock $script:HostScript.BackupInfo -ArgumentList $cfg.Volume, $Server, $FileName, $cfg.HelperImage
    $chunks = [math]::Max(1, [math]::Ceiling($info.SizeBytes / ($ChunkMB * 1MB)))
    for ($i = 0; $i -lt $chunks; $i++) {
        Write-Progress -Activity "Back-up $FileName naar $ToHost" -Status "Deel $($i + 1) van $chunks" -PercentComplete (100 * $i / $chunks)
        $data = Invoke-GsmOnSingleHost -GsmHost $source -ScriptBlock $script:HostScript.BackupReadChunk -ArgumentList $cfg.Volume, $Server, $FileName, $i, $ChunkMB, $cfg.HelperImage
        Invoke-GsmOnSingleHost -GsmHost $target -ScriptBlock $script:HostScript.BackupWriteChunk -ArgumentList $cfg.Volume, $Server, $FileName, "$data", ($i -eq 0), $cfg.HelperImage | Out-Null
    }
    Write-Progress -Activity "Back-up $FileName naar $ToHost" -Completed
    Invoke-GsmOnSingleHost -GsmHost $target -ScriptBlock $script:HostScript.BackupCommit -ArgumentList $cfg.Volume, $Server, $FileName, $info.Sha256, $cfg.HelperImage | Out-Null
    $info
}
