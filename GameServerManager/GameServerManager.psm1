Set-StrictMode -Version Latest

# Per-runspace context (the web interface sets the audit user per request runspace).
$script:GsmContext = @{ AuditUser = $null }

foreach ($folder in 'Private', 'Public') {
    $path = Join-Path $PSScriptRoot $folder
    foreach ($file in Get-ChildItem -Path $path -Filter '*.ps1' -File) {
        . $file.FullName
    }
}

# Existing config folders from older versions: make them private too (no-op on Windows).
if (Test-Path (Get-GsmConfigRoot)) { Protect-GsmFile -Path (Get-GsmConfigRoot) -Directory }
