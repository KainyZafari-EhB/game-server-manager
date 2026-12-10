# Own games: New-GameProfile, Remove-GameProfile, Test-GameProfile and the helpers behind them.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:valheim = @{
        Id = 'valheim'; DisplayName = 'Valheim'; Image = 'lloesche/valheim-server'; DataPath = '/config'
        Port = 'game 2456/udp', 'query 2457/udp'; ReadyText = 'Game server connected'
        MinMemoryGB = 4; MinCpuCores = 2; MinDiskGB = 4; Environment = 'SERVER_NAME=Vrienden', 'WORLD_NAME=Wereld'
    }
    function Clear-OwnProfile { Get-ChildItem (Join-Path $env:GSM_HOME 'profiles') -Filter *.psd1 | Remove-Item }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Parsing form input' {
    It 'reads "name port/protocol" ports' {
        $p = InModuleScope GameServerManager { ConvertFrom-GsmPortSpec -Spec 'game 2456/udp', ' ', 'rcon 25575/tcp' }
        $p | Should -HaveCount 2
        $p[0].Name | Should -Be 'game'; $p[0].ContainerPort | Should -Be 2456; $p[0].DefaultHostPort | Should -Be 2456; $p[0].Protocol | Should -Be 'udp'
        $p[1].Protocol | Should -Be 'tcp'
    }
    It 'rejects malformed ports with an example' -TestCases @(
        @{ Spec = '2456/udp' }, @{ Spec = 'game 2456' }, @{ Spec = 'game 70000/udp' }, @{ Spec = 'Game 1/udp' }, @{ Spec = 'game 1/sctp' }
    ) {
        InModuleScope GameServerManager -Parameters @{ S = $Spec } { { ConvertFrom-GsmPortSpec -Spec $S } | Should -Throw '*Ongeldige poort*' }
    }
    It 'reads NAME=value environment lines, allowing empty values and = in the value' {
        $e = InModuleScope GameServerManager { ConvertFrom-GsmEnvironmentSpec -Spec 'EULA=TRUE', '', 'EMPTY=', 'ARGS=-a=1 -b' }
        $e.EULA | Should -Be 'TRUE'; $e.EMPTY | Should -Be ''; $e.ARGS | Should -Be '-a=1 -b'
    }
    It 'rejects environment lines without a valid name' {
        InModuleScope GameServerManager { { ConvertFrom-GsmEnvironmentSpec -Spec 'no equals sign' } | Should -Throw '*NAAM=waarde*' }
        InModuleScope GameServerManager { { ConvertFrom-GsmEnvironmentSpec -Spec '1BAD=x' } | Should -Throw }
    }
}

Describe 'ConvertTo-GsmPsd1' {
    It 'writes data that reads back the same, with quotes and $() kept as plain text' {
        $value = [ordered]@{ Name = "Jan's `$(Remove-Item x) game"; N = 3; D = 1.5; On = $true; Off = $false; Nothing = $null; List = @('a', 'b'); Empty = @(); Map = @{ K = 'v' } }
        $text = & (Get-Module GameServerManager) { param($V) ConvertTo-GsmPsd1 -Value $V } $value
        $file = Join-Path $TestDrive 'roundtrip.psd1'
        Set-Content -Path $file -Value $text
        $back = Import-PowerShellDataFile -Path $file
        $back.Name | Should -Be "Jan's `$(Remove-Item x) game"
        $back.N | Should -Be 3; $back.D | Should -Be 1.5; $back.On | Should -BeTrue; $back.Off | Should -BeFalse
        $back.Nothing | Should -BeNullOrEmpty; $back.List | Should -Be @('a', 'b'); @($back.Empty).Count | Should -Be 0; $back.Map.K | Should -Be 'v'
    }
}

Describe 'Stricter profile validation' {
    It 'rejects unsafe or wrong values' -TestCases @(
        @{ Key = 'Image'; Value = 'nginx; rm -rf /'; Message = '*geen geldige Docker-imagenaam*' }
        @{ Key = 'DataPath'; Value = 'data'; Message = '*absoluut pad*' }
        @{ Key = 'DataPath'; Value = '/data/../etc'; Message = '*absoluut pad*' }
        @{ Key = 'ReadyPattern'; Value = 'Done ('; Message = '*ongeldige reguliere expressie*' }
        @{ Key = 'Id'; Value = 'Has Spaces'; Message = "*Id 'Has Spaces'*" }
    ) {
        $p = @{ Id = 'x1'; DisplayName = 'X'; Image = 'nginx:alpine'; DataPath = '/data'; ReadyPattern = 'ok'
            Ports = @(@{ Name = 'game'; ContainerPort = 1; Protocol = 'tcp'; DefaultHostPort = 1 }); MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 } }
        $p[$Key] = $Value
        (InModuleScope GameServerManager -Parameters @{ P = $p } { Test-GsmGameProfile -GameProfile $P }) -join '; ' | Should -BeLike $Message
    }
    It 'accepts the usual image name forms' -TestCases @(
        @{ Image = 'nginx' }, @{ Image = 'itzg/minecraft-server:latest' }, @{ Image = 'ghcr.io/owner/game-server:1.2.3' }, @{ Image = 'localhost:5000/my/game' }
    ) {
        InModuleScope GameServerManager -Parameters @{ I = $Image } { Test-GsmDockerImageName $I } | Should -BeTrue
    }
    It 'still accepts the built-in profiles' {
        (Get-GameProfile | Where-Object BuiltIn).Id | Should -Be @('factorio', 'minecraft-java', 'unturned')
    }
}

Describe 'New-GameProfile' {
    BeforeEach { Clear-OwnProfile }

    It 'adds a game that New-GameServer can use, marked as own' {
        $p = New-GameProfile @valheim
        $p.BuiltIn | Should -BeFalse
        $p.Ports.Name | Should -Be @('game', 'query')
        $p.Environment.SERVER_NAME | Should -Be 'Vrienden'
        $p.MinResources.CpuCores | Should -Be 2
        (Get-GameProfile).Id | Should -Contain 'valheim'
        (Get-GsmLog | Where-Object action -eq 'NewGameProfile').result | Should -Contain 'Success'
    }

    It 'searches the ready text literally (brackets and dots are not regex)' {
        $p = New-GameProfile @valheim -Force
        $q = New-GameProfile -Id 'lit' -DisplayName 'Lit' -Image 'nginx' -DataPath '/data' -Port 'game 80/tcp' -ReadyText 'Done (1.5s)! [ok]'
        'x Done (1.5s)! [ok] y' | Should -Match $q.ReadyPattern
        'Done (175s)! [ok]' | Should -Not -Match $q.ReadyPattern
        $p | Out-Null
    }

    It 'takes a regular expression with -ReadyPattern' {
        $q = New-GameProfile -Id 'rx' -DisplayName 'Rx' -Image 'nginx' -DataPath '/data' -Port 'game 80/tcp' -ReadyPattern 'Done \(\d+s\)'
        'Done (42s)' | Should -Match $q.ReadyPattern
    }

    It 'stores only the backup paths that were given, without slashes around them' {
        (New-GameProfile @valheim -BackupPath ' /worlds_local/ ', '', 'adminlist.txt').BackupPaths | Should -Be @('worlds_local', 'adminlist.txt')
    }

    It 'refuses to replace a built-in game' {
        { New-GameProfile @valheim -Id 'unturned' } | Should -Throw '*ingebouwde game*'
    }

    It 'refuses to overwrite an own game unless -Force is given' {
        New-GameProfile @valheim | Out-Null
        { New-GameProfile @valheim } | Should -Throw '*-Force*'
        (New-GameProfile @valheim -DisplayName 'Valheim 2' -Force).DisplayName | Should -Be 'Valheim 2'
    }

    It 'writes nothing when the profile is invalid' {
        { New-GameProfile @valheim -Image 'Not A Valid Image' } | Should -Throw '*ongeldig*'
        Test-Path (Join-Path $env:GSM_HOME 'profiles' 'valheim.psd1') | Should -BeFalse
    }

    It 'supports -WhatIf' {
        New-GameProfile @valheim -WhatIf
        Test-Path (Join-Path $env:GSM_HOME 'profiles' 'valheim.psd1') | Should -BeFalse
    }
}

Describe 'Remove-GameProfile' {
    BeforeEach {
        Clear-OwnProfile
        Get-ChildItem (Join-Path $env:GSM_HOME 'servers') -Filter *.json -ErrorAction SilentlyContinue | Remove-Item
        New-GameProfile @valheim | Out-Null
    }
    It 'removes an own game' {
        Remove-GameProfile -Id 'valheim' -Confirm:$false
        (Get-GameProfile).Id | Should -Not -Contain 'valheim'
    }
    It 'refuses built-in games' {
        { Remove-GameProfile -Id 'minecraft-java' -Confirm:$false } | Should -Throw '*ingebouwde game*'
    }
    It 'refuses while a server still uses the game' {
        InModuleScope GameServerManager { Save-GsmServerRecord -Record ([ordered]@{ Name = 'viking'; Game = 'valheim'; Host = 'local'; Container = 'gsm-viking'; Ports = @(); DesiredState = 'Stopped' }) }
        { Remove-GameProfile -Id 'valheim' -Confirm:$false } | Should -Throw '*viking*'
    }
}

Describe 'Test-GameProfile' {
    BeforeAll {
        Clear-OwnProfile
        New-GameProfile @valheim | Out-Null
        $script:HS = InModuleScope GameServerManager { $script:HostScript }
    }
    It 'runs the test container on the chosen host with the profile settings and returns the log' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $script:testArgs = $ArgumentList
            $script:testScript = $ScriptBlock.ToString()
            [pscustomobject]@{ Result = 'Ready'; Seconds = 42; ExitCode = $null; LogTail = @('loading', 'Game server connected') }
        }
        $r = Test-GameProfile -Id 'valheim' -HostName 'local' -TimeoutSeconds 120
        $r.Result | Should -Be 'Ready'
        $r.LogTail | Should -Contain 'Game server connected'
        $script:testScript | Should -Be $HS.ProfileTest.ToString()
        $spec = $script:testArgs[0]
        $spec.ContainerName | Should -Be 'gsm-test-valheim'
        $spec.Image | Should -Be 'lloesche/valheim-server'
        $spec.Environment.WORLD_NAME | Should -Be 'Wereld'
        $spec.Keys | Should -Not -Contain 'Ports'   # the test container publishes nothing
        $script:testArgs[1] | Should -Be ([regex]::Escape('Game server connected'))
        $script:testArgs[2] | Should -Be 120
        (Get-GsmLog | Where-Object action -eq 'TestGameProfile' | Select-Object -First 1).result | Should -Be 'Ready'
    }
    It 'uses the profile startup timeout when none is given' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { $script:testArgs = $ArgumentList; [pscustomobject]@{ Result = 'Timeout'; Seconds = 300; ExitCode = $null; LogTail = @() } }
        (Test-GameProfile -Id 'valheim' -HostName 'local').Result | Should -Be 'Timeout'
        $script:testArgs[2] | Should -Be 300
        (Get-GsmLog -Level WARNING | Where-Object action -eq 'TestGameProfile' | Select-Object -First 1).result | Should -Be 'Timeout'
    }
    It 'logs an error and throws when the host fails' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { throw 'pull failed' }
        { Test-GameProfile -Id 'valheim' -HostName 'local' } | Should -Throw '*pull failed*'
        (Get-GsmLog -Level ERROR | Where-Object action -eq 'TestGameProfile') | Should -Not -BeNullOrEmpty
    }
}

Describe 'Profile helpers' {
    It 'Get-GsmBuiltInProfileFolder is the module''s own Profiles folder' {
        InModuleScope GameServerManager { Join-Path (Get-GsmBuiltInProfileFolder) 'unturned.psd1' } | Should -Exist
    }
    It 'Test-GsmRegexPattern explains a broken or too long pattern' {
        InModuleScope GameServerManager {
            Test-GsmRegexPattern 'Done (\d+' | Should -Match 'ongeldige'
            Test-GsmRegexPattern ('a' * 201) | Should -Match '200'
            Test-GsmRegexPattern 'Done \(' | Should -BeNullOrEmpty
        }
    }
}
