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
