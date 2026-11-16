# Shared setup: import the module and point its config folder at an empty temp folder.
function Initialize-GsmTestEnvironment {
    $env:GSM_HOME = Join-Path ([System.IO.Path]::GetTempPath()) ("gsm-test-" + [guid]::NewGuid())
    Import-Module (Join-Path $PSScriptRoot '..' 'GameServerManager') -Force
}

function Clear-GsmTestEnvironment {
    if ($env:GSM_HOME -and (Test-Path $env:GSM_HOME)) { Remove-Item $env:GSM_HOME -Recurse -Force }
    Remove-Item Env:GSM_HOME -ErrorAction SilentlyContinue
}
