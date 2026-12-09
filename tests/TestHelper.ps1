# Shared setup: import the module and point its config folder at an empty temp folder.
function Initialize-GsmTestEnvironment {
    $env:GSM_HOME = Join-Path ([System.IO.Path]::GetTempPath()) ("gsm-test-" + [guid]::NewGuid())
    Import-Module (Join-Path $PSScriptRoot '..' 'GameServerManager') -Force
    # No version check against Docker Hub/Steam after a start in tests (it goes on the internet);
    # the tests of Test-GameServerUpdate call it themselves.
    $file = Join-Path (Initialize-GsmConfig) 'settings.json'
    $s = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
    $s.UpdateCheck = @{ OnStart = $false }
    $s.OutputAlerts = @{ Enabled = $false; RepeatMinutes = 15 }
    $s | ConvertTo-Json -Depth 6 | Set-Content $file
}

function Clear-GsmTestEnvironment {
    if ($env:GSM_HOME -and (Test-Path $env:GSM_HOME)) { Remove-Item $env:GSM_HOME -Recurse -Force }
    Remove-Item Env:GSM_HOME -ErrorAction SilentlyContinue
}
