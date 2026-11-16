#Requires -Version 7.4
# Runs the Pester tests.
#   ./Invoke-Tests.ps1                 unit tests (no Docker needed)
#   ./Invoke-Tests.ps1 -Integration    also the integration tests against real Docker
#   ./Invoke-Tests.ps1 -CodeCoverage
param([switch]$Integration, [switch]$CodeCoverage)

$config = New-PesterConfiguration
$config.Run.Path = Join-Path $PSScriptRoot 'tests'
$config.Output.Verbosity = 'Detailed'
$config.Run.Exit = $true
if (-not $Integration) { $config.Filter.ExcludeTag = 'Integration' }
if ($CodeCoverage) {
    $config.CodeCoverage.Enabled = $true
    $config.CodeCoverage.Path = Join-Path $PSScriptRoot 'GameServerManager'
}
Invoke-Pester -Configuration $config
