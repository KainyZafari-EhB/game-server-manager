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

Describe 'Resolve-GsmPortMapping with a following port (Unturned: query + game traffic)' {
    BeforeAll {
        $script:ut = @(
            @{ Name = 'game'; ContainerPort = 27015; Protocol = 'udp'; DefaultHostPort = 27015 }
            [pscustomobject]@{ Name = 'traffic'; ContainerPort = 27016; Protocol = 'udp'; FollowsPort = 'game'; Offset = 1 }
        )
    }

    It 'maps the second port right after the first' {
        $m = InModuleScope GameServerManager -Parameters @{ P = $ut } { Resolve-GsmPortMapping -ProfilePorts $P }
        $m.HostPort | Should -Be @(27015, 27016)
        $m.ContainerPort | Should -Be @(27015, 27016)
    }

    It 'skips a base port whose follower is taken, so a second server gets 27017/27018' {
        $m = InModuleScope GameServerManager -Parameters @{ P = $ut } { Resolve-GsmPortMapping -ProfilePorts $P -UsedPorts 'udp/27015', 'udp/27016' }
        $m.HostPort | Should -Be @(27017, 27018)
        $m = InModuleScope GameServerManager -Parameters @{ P = $ut } { Resolve-GsmPortMapping -ProfilePorts $P -UsedPorts 'udp/27016' }
        $m.HostPort | Should -Be @(27017, 27018)
    }

    It 'refuses a requested port whose follower is taken, and only accepts the base name' {
        { InModuleScope GameServerManager -Parameters @{ P = $ut } { Resolve-GsmPortMapping -ProfilePorts $P -Requested @{ game = 28000 } -UsedPorts 'udp/28001' } } |
            Should -Throw '*28000 is al in gebruik (of de poort erna*'
        { InModuleScope GameServerManager -Parameters @{ P = $ut } { Resolve-GsmPortMapping -ProfilePorts $P -Requested @{ traffic = 28001 } } } |
            Should -Throw "*Onbekende poortnaam 'traffic'*"
    }

    It 'the Unturned profile publishes two consecutive UDP ports' {
        $p = Get-GameProfile -Id unturned
        $m = InModuleScope GameServerManager -Parameters @{ P = $p.Ports } { Resolve-GsmPortMapping -ProfilePorts $P }
        ($m | ForEach-Object { "$($_.Protocol)/$($_.HostPort):$($_.ContainerPort)" }) | Should -Be @('udp/27015:27015', 'udp/27016:27016')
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

Describe 'Internet guide in a profile' {
    It 'accepts a plain .md file name and refuses paths (<Guide>)' -TestCases @(
        @{ Guide = 'minecraft-internet.md'; Ok = $true }, @{ Guide = '../README.md'; Ok = $false }, @{ Guide = '/etc/passwd'; Ok = $false }
        @{ Guide = 'sub/guide.md'; Ok = $false }, @{ Guide = 'guide.html'; Ok = $false }, @{ Guide = 'Guide.md'; Ok = $false }
    ) {
        $problems = InModuleScope GameServerManager -Parameters @{ G = $Guide } {
            Test-GsmGameProfile -GameProfile @{ Id = 'x'; DisplayName = 'x'; Image = 'x'; DataPath = '/d'; ReadyPattern = 'r'; InternetGuide = $G
                Ports = @(@{ Name = 'g'; ContainerPort = 1; Protocol = 'tcp'; DefaultHostPort = 1 }); MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 } }
        }
        ($problems.Count -eq 0) | Should -Be $Ok
    }
    It 'the <_> profile points to a guide that exists' -TestCases @('minecraft-java', 'unturned') {
        $guide = (Get-GameProfile -Id $_).InternetGuide
        Join-Path $PSScriptRoot '..' 'docs' $guide | Should -Exist
    }
}
