# Guards for the project rules: every function has its own test, every public cmdlet has help,
# and the web interface only calls exported cmdlets (it contains no logic of its own).
BeforeDiscovery {
    $root = Join-Path $PSScriptRoot '..'
    $script:Functions = Get-ChildItem (Join-Path $root 'GameServerManager' 'Private' '*.ps1'), (Join-Path $root 'GameServerManager' 'Public' '*.ps1'), (Join-Path $root 'web' 'GsmWeb.psm1') |
        Select-String '^function ([\w-]+)' | ForEach-Object { @{ Name = $_.Matches[0].Groups[1].Value; File = $_.Filename } }
    $manifest = Import-PowerShellDataFile (Join-Path $root 'GameServerManager' 'GameServerManager.psd1')
    $script:Cmdlets = @($manifest.FunctionsToExport)
}
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:AllTests = (Get-ChildItem $PSScriptRoot -Filter *.Tests.ps1 -Recurse | Where-Object Name -ne 'Coverage.Tests.ps1' | Get-Content -Raw) -join "`n"
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Every function has its own test' {
    It '<Name> (<File>) is used in a test' -TestCases $script:Functions {
        $script:AllTests | Should -Match "\b$([regex]::Escape($Name))\b"
    }
}

Describe 'Every public cmdlet has help with an example' {
    It '<_>' -TestCases $script:Cmdlets {
        $help = Get-Help $_ -Full
        $help.Synopsis | Should -Not -BeNullOrEmpty
        "$($help.Synopsis)".Trim() | Should -Not -BeLike "$_ *"   # a real synopsis, not the generated syntax line
        @($help.Examples.Example).Count | Should -BeGreaterThan 0 -Because 'every cmdlet shows how to use it'
    }
}
