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

Describe 'Update-GsmServerRecord' {
    It 'changes a fresh copy of the record, so earlier copies cannot undo it' {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'rec1'; Host = 'local'; DesiredState = 'Running'; Counter = 0 })
            $old = Get-GsmServerRecord -Name 'rec1'
            $null = Update-GsmServerRecord -Name 'rec1' -Change { param($x) $x.DesiredState = 'Stopped' }
            $null = Update-GsmServerRecord -Name 'rec1' -Change { param($x) $x.Counter = 1 }
            $now = Get-GsmServerRecord -Name 'rec1'
            $now.DesiredState | Should -Be 'Stopped'
            $now.Counter | Should -Be 1
            $old.DesiredState | Should -Be 'Running'
        }
    }
    It 'sees the variables of the caller' {
        InModuleScope GameServerManager {
            $wanted = 'from-caller'
            $null = Update-GsmServerRecord -Name 'rec1' -Change { param($x) $x.DesiredState = $wanted }
            (Get-GsmServerRecord -Name 'rec1').DesiredState | Should -Be 'from-caller'
        }
    }
    It 'returns nothing for a server that does not exist' {
        InModuleScope GameServerManager { Update-GsmServerRecord -Name 'nope' -Change { param($x) $x.A = 1 } } | Should -BeNullOrEmpty
    }
}

Describe 'Game profile versions' {
    It 'accepts the built-in Version settings and rejects an unknown method' {
        InModuleScope GameServerManager {
            $base = @{ Id = 'x'; DisplayName = 'X'; Image = 'i'; DataPath = '/d'; ReadyPattern = 'r'
                Ports = @(@{ Name = 'game'; Protocol = 'tcp'; ContainerPort = 1; DefaultHostPort = 1 }); MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 } }
            (Test-GsmGameProfile -GameProfile ($base + @{ Version = @{ Method = 'Env'; Env = 'VERSION' } })).Count | Should -Be 0
            (Test-GsmGameProfile -GameProfile ($base + @{ Version = @{ Method = 'FlagFile'; Path = '.gsm-update' } })).Count | Should -Be 0
            (Test-GsmGameProfile -GameProfile ($base + @{ Version = @{ Method = 'Magic' } })) -join ' ' | Should -Match 'Method'
            (Test-GsmGameProfile -GameProfile ($base + @{ Version = @{ Method = 'FlagFile'; Path = '../x' } })) -join ' ' | Should -Match 'ongeldig pad'
            $wl = @{ File = 'whitelist.json'; PlayerPattern = '^[a-z]+$'; Add = 'a {0}'; Remove = 'r {0}'; On = 'on'; Off = 'off' }
            (Test-GsmGameProfile -GameProfile ($base + @{ Whitelist = $wl; Console = @{ Method = 'Exec'; Command = @('x') } })).Count | Should -Be 0
            (Test-GsmGameProfile -GameProfile ($base + @{ Whitelist = $wl })) -join ' ' | Should -Match 'Console'
            (Test-GsmGameProfile -GameProfile ($base + @{ Whitelist = @{ File = '../etc/passwd' }; Console = @{ Method = 'Exec' } })) -join ' ' | Should -Match 'ongeldig pad'
        }
    }
    It 'builds the container with the fixed version and a memory limit' {
        InModuleScope GameServerManager {
            $spec = New-GsmContainerSpec -GameProfile (Get-GameProfile -Id 'minecraft-java') -Record ([pscustomobject]@{
                Name = 'v1'; Game = 'minecraft-java'; Ports = @([pscustomobject]@{ HostPort = 25570; ContainerPort = 25565; Protocol = 'tcp' }); MemoryGB = 3; GameVersion = '1.20.1' })
            $spec.Environment.VERSION | Should -Be '1.20.1'
            $spec.Environment.MEMORY | Should -Be '3G'
            $spec.MemoryLimitGB | Should -Be 4
            $spec.Ports | Should -Be '25570:25565/tcp'
        }
    }
}
