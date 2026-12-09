# Live server output: parsing Docker's timestamped log lines and the cmdlet that reads them.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    InModuleScope GameServerManager {
        Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; DesiredState = 'Running' })
        Save-GsmServerRecord -Record ([ordered]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Container = 'gsm-ut'; DesiredState = 'Running' })
    }
    $script:esc = [char]27
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'ConvertTo-GsmDockerTime' {
    It 'reads Docker timestamps with 9 decimals' {
        $t = InModuleScope GameServerManager { ConvertTo-GsmDockerTime '2026-12-09T10:00:01.123456789Z' }
        $t.UtcDateTime | Should -Be ([datetime]::new(2026, 12, 9, 10, 0, 1, 123).AddTicks(4567))
    }
    It 'reads timestamps without decimals' {
        (InModuleScope GameServerManager { ConvertTo-GsmDockerTime '2026-12-09T10:00:01Z' }).Second | Should -Be 1
    }
    It 'returns nothing for text that is not a timestamp' {
        InModuleScope GameServerManager { ConvertTo-GsmDockerTime 'Error:' } | Should -BeNullOrEmpty
    }
}

Describe 'ConvertFrom-GsmOutputLine' {
    It 'splits timestamp and text and keeps the order' {
        $r = @(InModuleScope GameServerManager { ConvertFrom-GsmOutputLine -Lines '2026-12-09T10:00:01.1Z eerste', '2026-12-09T10:00:02.2Z tweede regel' })
        $r.Text | Should -Be @('eerste', 'tweede regel')
        $r[1].Stamp | Should -Be '2026-12-09T10:00:02.2Z'
    }
    It 'removes terminal colour codes and carriage returns (Unturned runs in a terminal)' {
        $line = "2026-12-09T10:00:01.1Z $esc[32mLoading level: 100%$esc[0m`r"
        (InModuleScope GameServerManager -Parameters @{ L = $line } { ConvertFrom-GsmOutputLine -Lines $L }).Text | Should -Be 'Loading level: 100%'
    }
    It 'leaves out empty lines, lines without timestamp and lines that match the skip pattern' {
        $r = @(InModuleScope GameServerManager {
            ConvertFrom-GsmOutputLine -SkipPattern 'Shader' -Lines '2026-12-09T10:00:01Z  ', 'Error response from daemon', '2026-12-09T10:00:02Z Shader x', '2026-12-09T10:00:03Z echt'
        })
        $r.Text | Should -Be @('echt')
    }
    It 'returns only lines after the given stamp (no line twice when polling)' {
        $r = @(InModuleScope GameServerManager {
            ConvertFrom-GsmOutputLine -After '2026-12-09T10:00:02.200000001Z' -Lines '2026-12-09T10:00:01Z a', '2026-12-09T10:00:02.200000001Z b', '2026-12-09T10:00:03Z c'
        })
        $r.Text | Should -Be @('c')
    }
}

Describe 'Get-GameServerOutput' {
    BeforeEach {
        $script:calls = [System.Collections.Generic.List[object]]::new()
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $script:calls.Add($ArgumentList)
            '2026-12-09T10:00:01Z [Server thread/INFO]: Starting'
            '2026-12-09T10:00:05Z [Server thread/INFO]: Done (3.2s)! For help, type "help"'
        }
    }
    It 'reads the log of the server container with the tail' {
        $r = @(Get-GameServerOutput -Name 'mc' -Tail 50)
        $r.Count | Should -Be 2
        $r[-1].Text | Should -BeLike '*Done*'
        $calls[0][0] | Should -Be 'gsm-mc'
        $calls[0][1] | Should -Be ''
        $calls[0][2] | Should -Be 50
    }
    It 'asks the host only from the given stamp and drops that line itself' {
        $r = @(Get-GameServerOutput -Name 'mc' -After '2026-12-09T10:00:01Z')
        $calls[0][1] | Should -Be '2026-12-09T10:00:01Z'
        $r.Text | Should -Be @('[Server thread/INFO]: Done (3.2s)! For help, type "help"')
    }
    It 'uses the skip pattern of the game profile' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { '2026-12-09T10:00:01Z WARNING: Shader Unsupported'; '2026-12-09T10:00:02Z Server Code: 123' }
        (Get-GameServerOutput -Name 'ut').Text | Should -Be 'Server Code: 123'
    }
    It 'keeps polling with -Follow and only asks for newer lines' {
        $script:round = 0
        Mock Start-Sleep -ModuleName GameServerManager -MockWith { $script:round++; if ($script:round -ge 2) { throw 'stop' } }
        { Get-GameServerOutput -Name 'mc' -Follow | Out-Null } | Should -Throw 'stop'
        $calls.Count | Should -Be 2
        $calls[1][1] | Should -Be '2026-12-09T10:00:05Z'
    }
    It 'refuses an invalid stamp and an unknown server' {
        { Get-GameServerOutput -Name 'mc' -After 'gisteren' } | Should -Throw '*Ongeldige tijd*'
        { Get-GameServerOutput -Name 'nope' } | Should -Throw '*Onbekende server*'
    }
}

Describe 'Profile check for OutputSkipPattern' {
    It 'rejects a pattern that is not a valid regex' {
        $p = @{ Id = 'x'; DisplayName = 'X'; Image = 'x'; DataPath = '/d'; ReadyPattern = 'r'; OutputSkipPattern = '(('
                Ports = @(@{ Name = 'game'; ContainerPort = 1; Protocol = 'tcp'; DefaultHostPort = 1 }); MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 } }
        (InModuleScope GameServerManager -Parameters @{ P = $p } { Test-GsmGameProfile -GameProfile $P }) | Should -Contain 'OutputSkipPattern: geen geldige regex'
    }
}

Describe 'HostScript.Output on real Docker' -Tag 'Integration' {
    BeforeDiscovery {
        $script:dockerOk = $false
        try { $null = & docker version --format '{{.Server.Version}}' 2>$null; $script:dockerOk = ($LASTEXITCODE -eq 0) } catch { }
    }
    It 'returns timestamped lines and only the newer ones with Since' -Skip:(-not $dockerOk) {
        $c = 'gsm-it-out-' + (Get-Random -Maximum 99999)
        & docker run -d --name $c alpine:3.20 sh -c 'echo een; sleep 1; echo twee; sleep 60' | Out-Null
        try {
            Start-Sleep -Seconds 2
            $hs = InModuleScope GameServerManager { $script:HostScript.Output }
            $all = @(& $hs $c '' 10)
            $all.Count | Should -Be 2
            $all[0] | Should -Match '^\d{4}-\d\d-\d\dT.* een$'
            $first = ($all[0] -split ' ')[0]
            $newer = @(InModuleScope GameServerManager -Parameters @{ L = @(& $hs $c $first 10); A = $first } { ConvertFrom-GsmOutputLine -Lines $L -After $A })
            $newer.Text | Should -Be @('twee')
        }
        finally { & docker rm -f $c | Out-Null }
    }
}
