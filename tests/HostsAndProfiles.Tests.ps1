BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Host management' {
    It 'adds a host and guesses WinRM for a remote address' {
        $h = Add-GsmHost -Name 'pc-jan' -Address '192.168.1.20'
        $h.Transport | Should -Be 'WinRM'
        (Get-GsmHost -Name 'pc-jan').Address | Should -Be '192.168.1.20'
    }

    It 'refuses a duplicate host name' {
        { Add-GsmHost -Name 'pc-jan' -Address '10.0.0.1' } | Should -Throw '*bestaat al*'
    }

    It 'throws a helpful error for an unknown host' {
        { Get-GsmHost -Name 'nope' } | Should -Throw "*Host 'nope' bestaat niet*"
    }

    It 'refuses to remove a host that still has servers' {
        InModuleScope GameServerManager { Save-GsmServerRecord -Record ([ordered]@{ Name = 'keep'; Host = 'pc-jan' }) }
        { Remove-GsmHost -Name 'pc-jan' -Confirm:$false } | Should -Throw '*nog servers*'
        InModuleScope GameServerManager { Remove-GsmServerRecord -Name 'keep' }
    }

    It 'removes a host' {
        Remove-GsmHost -Name 'pc-jan' -Confirm:$false
        (Get-GsmHost).Name | Should -Not -Contain 'pc-jan'
    }

    It 'builds SSH and WinRM remoting parameters' {
        InModuleScope GameServerManager {
            (Get-GsmRemotingParameter -GsmHost ([pscustomobject]@{ Transport = 'SSH'; Address = 'srv'; User = 'kz' })).UserName | Should -Be 'kz'
            (Get-GsmRemotingParameter -GsmHost ([pscustomobject]@{ Transport = 'WinRM'; Address = 'srv'; User = '' })).ComputerName | Should -Be 'srv'
            Get-GsmRemotingParameter -GsmHost ([pscustomobject]@{ Transport = 'Local'; Address = 'localhost'; User = '' }) | Should -BeNullOrEmpty
        }
    }
}

Describe 'Invoke-GsmOnHost' {
    It 'runs on several hosts in parallel and isolates failures per host' {
        $hosts = @(
            [pscustomobject]@{ Name = 'a'; Address = 'localhost'; Transport = 'Local'; User = '' }
            [pscustomobject]@{ Name = 'b'; Address = 'localhost'; Transport = 'Local'; User = '' }
        )
        $results = InModuleScope GameServerManager -Parameters @{ H = $hosts } {
            Invoke-GsmOnHost -GsmHost $H -ArgumentMap @{ a = @(1); b = @(0) } -ScriptBlock {
                param($ok) if ($ok) { 'fine' } else { throw 'kapot' }
            }
        }
        ($results | Where-Object Host -eq 'a').Output | Should -Be 'fine'
        ($results | Where-Object Host -eq 'b').Success | Should -BeFalse
        ($results | Where-Object Host -eq 'b').Error | Should -Be 'kapot'
    }

    It 'passes an array as a single argument' {
        $h = [pscustomobject]@{ Name = 'a'; Address = 'localhost'; Transport = 'Local'; User = '' }
        $r = InModuleScope GameServerManager -Parameters @{ H = $h } {
            Invoke-GsmOnHost -GsmHost $H -ArgumentList @(, [string[]]@('x', 'y')) -ScriptBlock { param([string[]]$Names) $Names.Count }
        }
        $r.Output | Should -Be 2
    }
}

Describe 'Get-GameProfile' {
    It 'loads the built-in profiles' {
        (Get-GameProfile).Id | Should -Contain 'minecraft-java'
        (Get-GameProfile).Id | Should -Contain 'unturned'
    }

    It 'describes Unturned as UDP and Minecraft as TCP' {
        (Get-GameProfile -Id 'unturned').Ports.Protocol | Should -Not -Contain 'tcp'
        (Get-GameProfile -Id 'minecraft-java').Ports[0].Protocol | Should -Be 'tcp'
    }

    It 'loads a new game from the config profiles folder without code changes' {
        @'
@{ Id = 'testgame'; DisplayName = 'Test'; Image = 'x/y:1'; DataPath = '/data'
   Ports = @(@{ Name = 'game'; ContainerPort = 1234; Protocol = 'udp'; DefaultHostPort = 1234 })
   MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 }; ReadyPattern = 'ready' }
'@ | Set-Content (Join-Path $env:GSM_HOME 'profiles' 'testgame.psd1')
        (Get-GameProfile -Id 'testgame').Image | Should -Be 'x/y:1'
    }

    It 'skips an invalid profile with a warning' {
        "@{ Id = 'broken' }" | Set-Content (Join-Path $env:GSM_HOME 'profiles' 'broken.psd1')
        (Get-GameProfile -WarningAction SilentlyContinue).Id | Should -Not -Contain 'broken'
    }

    It 'throws for an unknown game' {
        { Get-GameProfile -Id 'tetris' } | Should -Throw '*Onbekende game*'
    }

    It 'built-in ready patterns match real output' {
        'Done (12.345s)! For help, type "help"' | Should -Match (Get-GameProfile -Id 'minecraft-java').ReadyPattern
    }
}


Describe 'Built-in profiles' {
    It 'loads every profile file in the module (a broken one would be skipped silently)' {
        $files = Get-ChildItem (Join-Path $PSScriptRoot '..' 'GameServerManager' 'Profiles') -Filter *.psd1
        foreach ($f in $files) {
            { Import-PowerShellDataFile $f.FullName } | Should -Not -Throw -Because $f.Name
        }
        $loaded = @(Get-GameProfile -WarningAction SilentlyContinue | Where-Object { $_.Source -in $files.FullName })
        $loaded.Count | Should -Be $files.Count
    }
}

Describe 'Factorio profile' {
    It 'is shipped, valid, and uses one UDP port and RCON through docker exec' {
        $p = Get-GameProfile -Id factorio
        $p.Ports.Count | Should -Be 1
        $p.Ports[0].Protocol | Should -Be 'udp'
        $p.Console.Command | Should -Be @('rcon')
        InModuleScope GameServerManager { Test-GsmGameProfile -GameProfile (Import-PowerShellDataFile (Get-GameProfile -Id factorio).Source) } | Should -BeNullOrEmpty
    }
    It 'has no Lua (/c) commands among its buttons: those turn achievements off for good' {
        (Get-GameProfile -Id factorio).Actions.Template | Where-Object { $_ -like '/c *' } | Should -BeNullOrEmpty
    }
    It 'refuses a password without pointing to a whitelist it does not have' {
        Add-GsmHost -Name 'pc-fac' -Address '10.0.0.9' -ErrorAction SilentlyContinue | Out-Null
        { New-GameServer -Name 'fac' -Game factorio -HostName 'pc-fac' -Password (ConvertTo-SecureString 'x' -AsPlainText -Force) } |
            Should -Throw 'Game ''factorio'' ondersteunt geen serverwachtwoord.'
    }
}
