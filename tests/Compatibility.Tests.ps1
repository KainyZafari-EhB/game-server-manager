# The host scripts run ON the hosts, and a Windows host may only have Windows PowerShell 5.1.
# These checks use PSScriptAnalyzer's official 5.1 profiles (syntax, commands and .NET types).
BeforeAll {
    $script:HostScriptFile = Join-Path $PSScriptRoot '..' 'GameServerManager' 'Private' 'HostScripts.ps1'
    $p51 = @('win-8_x64_10.0.17763.0_5.1.17763.316_x64_4.0.30319.42000_framework',     # Windows Server 2019
             'win-48_x64_10.0.17763.0_5.1.17763.316_x64_4.0.30319.42000_framework')    # Windows 10
    $script:Compat = @{ Rules = @{
        PSUseCompatibleSyntax   = @{ Enable = $true; TargetVersions = @('5.1') }
        PSUseCompatibleCommands = @{ Enable = $true; TargetProfiles = $p51 }
        PSUseCompatibleTypes    = @{ Enable = $true; TargetProfiles = $p51 } } }
    $script:CompatRules = 'PSUseCompatibleSyntax', 'PSUseCompatibleCommands', 'PSUseCompatibleTypes'
}

Describe 'Host scripts run on Windows PowerShell 5.1' {
    It 'the check itself finds PowerShell 7-only code (so a clean result means something)' {
        $bad = Join-Path ([System.IO.Path]::GetTempPath()) "ps7only-$([guid]::NewGuid()).ps1"
        Set-Content -Path $bad -Value @'
$a = $x ? 1 : 2
$b = $x ?? 3
1..3 | ForEach-Object -Parallel { $_ }
Get-Error
'@
        try { $found = @(Invoke-ScriptAnalyzer -Path $bad -Settings $script:Compat -IncludeRule $script:CompatRules) }
        finally { Remove-Item $bad }
        @($found.Line | Sort-Object -Unique) | Should -Be @(1, 2, 3, 4)   # every bad line is found
    }

    It 'uses no syntax, commands or .NET types that 5.1 lacks' {
        $found = @(Invoke-ScriptAnalyzer -Path $script:HostScriptFile -Settings $script:Compat -IncludeRule $script:CompatRules)
        ($found | ForEach-Object { "regel $($_.Line): $($_.Message)" }) -join "`n" | Should -BeNullOrEmpty
    }

    It 'puts no double quotes inside single-quoted strings (5.1 mangles them in arguments for sh -c)' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:HostScriptFile, [ref]$null, [ref]$null)
        $bad = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                $n.StringConstantType -eq 'SingleQuoted' -and $n.Value.Contains('"') }, $true)
        ($bad | ForEach-Object { "regel $($_.Extent.StartLineNumber): $($_.Value)" }) -join "`n" | Should -BeNullOrEmpty
    }

    It 'every host script is self-contained: it calls no functions of the module' {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:HostScriptFile, [ref]$null, [ref]$null)
        $calls = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) |
            ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -match '-Gsm|GameServer' } | Sort-Object -Unique
        $calls | Should -BeNullOrEmpty
    }
}
