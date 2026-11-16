#Requires -Version 7.2
# Runs all Pester tests. Usage: ./Invoke-Tests.ps1 [-CodeCoverage]
param([switch]$CodeCoverage)

$config = New-PesterConfiguration
$config.Run.Path = Join-Path $PSScriptRoot 'tests'
$config.Output.Verbosity = 'Detailed'
$config.Run.Exit = $true
if ($CodeCoverage) {
    $config.CodeCoverage.Enabled = $true
    $config.CodeCoverage.Path = Join-Path $PSScriptRoot 'GameServerManager'
}
Invoke-Pester -Configuration $config
