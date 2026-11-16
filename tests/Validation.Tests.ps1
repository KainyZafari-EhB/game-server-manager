BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Test-GsmServerName' {
    It 'accepts <Name>' -ForEach @(@{ Name = 'survival' }, @{ Name = 'mc-1' }, @{ Name = '2b' }) {
        InModuleScope GameServerManager -Parameters @{ Name = $Name } { Test-GsmServerName $Name } | Should -BeTrue
    }
    It 'rejects <Name>' -ForEach @(@{ Name = 'A' }, @{ Name = 'Survival' }, @{ Name = '-x' }, @{ Name = 'a b' }, @{ Name = 'a/../b' }) {
        InModuleScope GameServerManager -Parameters @{ Name = $Name } { Test-GsmServerName $Name } | Should -BeFalse
    }
}

Describe 'Test-GsmResourceRequirement' {
    It 'is ok when the host has enough of everything' {
        $r = InModuleScope GameServerManager {
            Test-GsmResourceRequirement -Available @{ FreeMemoryGB = 8; CpuCores = 4; FreeDiskGB = 100 } -Required @{ MemoryGB = 4; CpuCores = 2; DiskGB = 5 }
        }
        $r.Ok | Should -BeTrue
        $r.Problems | Should -BeNullOrEmpty
    }

    It 'explains a RAM shortage with numbers' {
        $r = InModuleScope GameServerManager {
            Test-GsmResourceRequirement -Available @{ FreeMemoryGB = 2; CpuCores = 4; FreeDiskGB = 100 } -Required @{ MemoryGB = 4; CpuCores = 1; DiskGB = 5 }
        }
        $r.Ok | Should -BeFalse
        $r.Problems | Should -Be @('Onvoldoende RAM: 2 GB vrij, 4 GB nodig')
    }

    It 'reports every missing resource' {
        $r = InModuleScope GameServerManager {
            Test-GsmResourceRequirement -Available @{ FreeMemoryGB = 1; CpuCores = 1; FreeDiskGB = 1 } -Required @{ MemoryGB = 4; CpuCores = 2; DiskGB = 5 }
        }
        $r.Problems.Count | Should -Be 3
    }
}

Describe 'Resolve-GsmPortMapping' {
    BeforeAll {
        $script:ports = @(
            @{ Name = 'game'; ContainerPort = 27015; Protocol = 'udp'; DefaultHostPort = 27015 }
            @{ Name = 'query'; ContainerPort = 27016; Protocol = 'udp'; DefaultHostPort = 27016 }
        )
    }

    It 'uses the profile defaults when they are free' {
        $m = InModuleScope GameServerManager -Parameters @{ P = $ports } { Resolve-GsmPortMapping -ProfilePorts $P }
        $m.HostPort | Should -Be @(27015, 27016)
        $m.Protocol | Should -Be @('udp', 'udp')
    }

    It 'treats TCP and UDP separately' {
        $m = InModuleScope GameServerManager -Parameters @{ P = $ports } { Resolve-GsmPortMapping -ProfilePorts $P -UsedPorts 'tcp/27015' }
        $m[0].HostPort | Should -Be 27015
    }

    It 'picks the next free port when a default is taken, without colliding with itself' {
        $m = InModuleScope GameServerManager -Parameters @{ P = $ports } { Resolve-GsmPortMapping -ProfilePorts $P -UsedPorts 'udp/27015' }
        $m.HostPort | Should -Be @(27016, 27017)
    }

    It 'honours an explicit free port' {
        $m = InModuleScope GameServerManager -Parameters @{ P = $ports } { Resolve-GsmPortMapping -ProfilePorts $P -Requested @{ game = 28000 } }
        $m[0].HostPort | Should -Be 28000
    }

    It 'refuses an explicit port that is in use' {
        { InModuleScope GameServerManager -Parameters @{ P = $ports } { Resolve-GsmPortMapping -ProfilePorts $P -Requested @{ game = 28000 } -UsedPorts 'udp/28000' } } |
            Should -Throw '*UDP 28000 is al in gebruik*'
    }

    It 'refuses an unknown port name' {
        { InModuleScope GameServerManager -Parameters @{ P = $ports } { Resolve-GsmPortMapping -ProfilePorts $P -Requested @{ rcon = 1 } } } |
            Should -Throw '*Onbekende poortnaam*'
    }

    It 'fails when no port in the search range is free' {
        $used = 27015..27020 | ForEach-Object { "udp/$_" }
        { InModuleScope GameServerManager -Parameters @{ P = $ports; U = $used } { Resolve-GsmPortMapping -ProfilePorts $P -UsedPorts $U -SearchRange 3 } } |
            Should -Throw '*geen vrije UDP-poort*'
    }
}

Describe 'Get-GsmServerStatus' {
    It 'returns <Expected> when desired=<Desired>, running=<Running>' -ForEach @(
        @{ Desired = 'Running'; Running = $true;  Expected = 'Running' }
        @{ Desired = 'Running'; Running = $false; Expected = 'Crashed' }
        @{ Desired = 'Stopped'; Running = $false; Expected = 'Stopped' }
    ) {
        InModuleScope GameServerManager -Parameters @{ D = $Desired; R = $Running } {
            $rec = [pscustomobject]@{ DesiredState = $D; LastRecoveredAt = $null; LastStartedBy = 'user' }
            Get-GsmServerStatus -Record $rec -Container ([pscustomobject]@{ Running = $R })
        } | Should -Be $Expected
    }

    It 'returns Recovered when the monitor restarted it' {
        InModuleScope GameServerManager {
            $rec = [pscustomobject]@{ DesiredState = 'Running'; LastRecoveredAt = (Get-Date).ToString('o'); LastStartedBy = 'monitor' }
            Get-GsmServerStatus -Record $rec -Container ([pscustomobject]@{ Running = $true })
        } | Should -Be 'Recovered'
    }

    It 'returns Missing / Unknown' {
        InModuleScope GameServerManager {
            $rec = [pscustomobject]@{ DesiredState = 'Running' }
            Get-GsmServerStatus -Record $rec -Container $null
            Get-GsmServerStatus -Record $rec -Container $null -HostReachable $false
        } | Should -Be @('Missing', 'Unknown')
    }
}
