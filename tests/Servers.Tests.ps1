BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment

    # Fake host: plenty of resources, port 25565 already bound. Docker calls are recorded
    # in $script:FakeHost (Pester 6 runs mock bodies in the test file's scope).
    function Set-FakeHost {
        param([double]$FreeMemoryGB = 16, [string[]]$UsedPorts = @('tcp/25565'))
        $script:HS = InModuleScope GameServerManager { $script:HostScript }
        $script:FakeHost = @{ Mem = $FreeMemoryGB; Used = $UsedPorts; Calls = [System.Collections.Generic.List[string]]::new(); LastSpec = $null
            Code = '90297633548510233'; TokenError = $null }
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $fake = $script:FakeHost
            # Identify which host script was sent (Pester hands the mock a copy, so compare text).
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            if ($kind -eq 'Resources') {
                [pscustomobject]@{ FreeMemoryGB = $fake.Mem; CpuCores = 4; FreeDiskGB = 100 }
            }
            elseif ($kind -eq 'UsedPorts') { $fake.Used }
            elseif ($kind -eq 'Health') { [pscustomobject]@{ Exists = $true; Running = $true; Ready = $true; ExitCode = 0 } }
            elseif ($kind -eq 'CreateContainer') { $fake.Calls.Add('create'); $fake.LastSpec = $ArgumentList[0]; 'abc123' }
            elseif ($kind -eq 'SetConfigLine') { $fake.Calls.Add("config:$($ArgumentList[1])|$($ArgumentList[2])|$($ArgumentList[3])") }
            elseif ($kind -eq 'RemoveContainer') { $fake.Calls.Add("remove:$($ArgumentList[2])") }
            elseif ($kind -eq 'RemoveConfigLine') { $fake.Calls.Add("unconfig:$($ArgumentList[1])|$($ArgumentList[2])") }
            elseif ($kind -eq 'Addresses') { '192.168.1.50' }
            elseif ($kind -eq 'LogMatch') { if ($ArgumentList[1] -match 'Server Code') { $fake.Code } else { $fake.TokenError } }
            elseif ($kind -eq 'StopContainer' -or $kind -eq 'StartContainer') { $fake.Calls.Add($kind) }
            else { throw 'unexpected host script' }
        }
        # The newest Minecraft version, as Mojang's version manifest gives it.
        Mock Invoke-RestMethod -ModuleName GameServerManager -MockWith { [pscustomobject]@{ latest = [pscustomobject]@{ release = '1.21.4'; snapshot = '25w01a' } } }
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            foreach ($h in $GsmHost) {
                if ($ScriptBlock.ToString() -eq $script:HS.ContainerState.ToString()) {
                    $out = foreach ($f in Get-ChildItem (Join-Path $env:GSM_HOME 'servers') -Filter *.json) {
                        $r = Get-Content $f -Raw | ConvertFrom-Json
                        [pscustomobject]@{ Server = $r.Name; Container = $r.Container; Running = ($r.DesiredState -eq 'Running'); ExitCode = 0; StartedAt = 'now' }
                    }
                    [pscustomobject]@{ Host = $h.Name; Success = $true; Output = $out; Error = $null }
                }
                else {
                    $script:FakeHost.Calls.Add("hostaction:$($h.Name)")
                    [pscustomobject]@{ Host = $h.Name; Success = $true; Output = $null; Error = $null }
                }
            }
        }
    }
    function Get-FakeCall { $script:FakeHost.Calls }
    function Get-FakeSpec { $script:FakeHost.LastSpec }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'New-GameServer' {
    BeforeEach {
        Get-ChildItem (Join-Path $env:GSM_HOME 'servers') -Filter *.json -ErrorAction SilentlyContinue | Remove-Item
        Set-FakeHost
    }

    It 'creates and starts a Minecraft server, skipping the bound default port' {
        $s = New-GameServer -Name 'survival' -Game 'minecraft-java' -HostName 'local'
        $s.Status | Should -Be 'Running'
        $s.Ports | Should -Be 'tcp/25566'
        Get-FakeCall | Should -Contain 'create'
        $spec = Get-FakeSpec
        $spec.Environment.EULA | Should -Be 'TRUE'
        $spec.Environment.MEMORY | Should -Be '2G'
        $spec.Labels.'gsm.server' | Should -Be 'survival'
    }

    It 'fixes the newest Minecraft version, so a restart never upgrades the world' {
        $s = New-GameServer -Name 'pinned' -Game 'minecraft-java' -HostName 'local' -NoStart
        (Get-FakeSpec).Environment.VERSION | Should -Be '1.21.4'
        $s.GameVersion | Should -Be '1.21.4'
    }

    It 'uses the requested Minecraft version without looking up the newest' {
        New-GameServer -Name 'old' -Game 'minecraft-java' -HostName 'local' -GameVersion '1.20.1' -NoStart | Out-Null
        (Get-FakeSpec).Environment.VERSION | Should -Be '1.20.1'
        Should -Invoke Invoke-RestMethod -ModuleName GameServerManager -Times 0
    }

    It 'refuses to create a server when the newest version cannot be looked up' {
        Mock Invoke-RestMethod -ModuleName GameServerManager -MockWith { throw 'no network' }
        { New-GameServer -Name 'offline' -Game 'minecraft-java' -HostName 'local' } | Should -Throw '*-GameVersion*'
        Get-FakeCall | Should -Not -Contain 'create'
    }

    It 'refuses an invalid version and a version for Unturned' {
        { New-GameServer -Name 'badver' -Game 'minecraft-java' -HostName 'local' -GameVersion '1.2; rm' } | Should -Throw '*Ongeldige versie*'
        { New-GameServer -Name 'utver' -Game 'unturned' -HostName 'local' -GameVersion '3.0' } | Should -Throw '*geen versie gekozen*'
    }

    It 'limits the container memory to the server memory plus overhead' {
        New-GameServer -Name 'limited' -Game 'minecraft-java' -HostName 'local' -MemoryGB 4 -NoStart | Out-Null
        (Get-FakeSpec).MemoryLimitGB | Should -Be 5
    }

    It 'does not refuse a start on a host whose resources cannot be read' {
        # The fake host answers the parallel Resources call without output.
        New-GameServer -Name 'unread' -Game 'minecraft-java' -HostName 'local' -NoStart | Out-Null
        Start-GameServer -Name 'unread'
        (Get-GameServer -Name 'unread').Status | Should -Be 'Running'
    }

    It 'does not create anything when RAM is insufficient and says why' {
        Set-FakeHost -FreeMemoryGB 2
        { New-GameServer -Name 'big' -Game 'minecraft-java' -HostName 'local' -MemoryGB 4 -WarningAction SilentlyContinue } |
            Should -Throw '*Onvoldoende RAM: 2 GB vrij, 4 GB nodig*'
        Get-FakeCall | Should -Not -Contain 'create'
        Get-GameServer | Should -BeNullOrEmpty
    }

    It 'gives two servers on one host different ports' {
        New-GameServer -Name 'one' -Game 'unturned' -HostName 'local' -NoStart | Out-Null
        $two = New-GameServer -Name 'two' -Game 'unturned' -HostName 'local' -NoStart
        $two.Ports | Should -Be 'udp/27016'
        $two.Status | Should -Be 'Stopped'
    }

    It 'refuses a duplicate name' {
        New-GameServer -Name 'dup' -Game 'minecraft-java' -HostName 'local' -NoStart | Out-Null
        { New-GameServer -Name 'dup' -Game 'minecraft-java' -HostName 'local' } | Should -Throw '*bestaat al*'
    }

    It 'refuses an invalid name before contacting the host' {
        { New-GameServer -Name 'Bad Name' -Game 'minecraft-java' -HostName 'local' } | Should -Throw '*Ongeldige servernaam*'
        Should -Invoke Invoke-GsmOnSingleHost -ModuleName GameServerManager -Times 0
    }

    It 'refuses a requested port that is in use' {
        { New-GameServer -Name 'clash' -Game 'minecraft-java' -HostName 'local' -Port @{ game = 25565 } -WarningAction SilentlyContinue } |
            Should -Throw '*TCP 25565 is al in gebruik*'
    }

    It 'cleans up when container creation fails' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -ParameterFilter { $ScriptBlock.ToString() -eq $script:HS.CreateContainer.ToString() } -MockWith { throw 'pull failed' }
        { New-GameServer -Name 'broken' -Game 'minecraft-java' -HostName 'local' } | Should -Throw '*Installatie van*mislukt*'
        Get-FakeCall | Should -Contain 'remove:True'
        Get-GameServer | Where-Object Name -eq 'broken' | Should -BeNullOrEmpty
    }

    It 'writes the Unturned password to Commands.dat before starting' {
        $pw = ConvertTo-SecureString 'Geheim123!' -AsPlainText -Force
        New-GameServer -Name 'ut1' -Game 'unturned' -HostName 'local' -Password $pw | Out-Null
        $calls = @(Get-FakeCall)
        $calls | Should -Contain 'config:Servers/Default/Server/Commands.dat|Password|Geheim123!'
        [array]::IndexOf($calls, 'config:Servers/Default/Server/Commands.dat|Password|Geheim123!') | Should -BeLessThan ([array]::IndexOf($calls, 'hostaction:local'))
    }

    It 'keeps only whether a password is set, never the password itself' {
        $pw = ConvertTo-SecureString 'Geheim123!' -AsPlainText -Force
        New-GameServer -Name 'ut2' -Game 'unturned' -HostName 'local' -Password $pw -NoStart | Out-Null
        Get-Content (Join-Path $env:GSM_HOME 'servers/ut2.json') -Raw | Should -Not -Match 'Geheim123'
        (Get-GameServerJoinInfo 'ut2').PasswordRequired | Should -BeTrue
    }

    It 'removes a plain-text password left by an older version from the server file' {
        InModuleScope GameServerManager { Save-GsmServerRecord -Record ([ordered]@{ Name = 'legacy'; Game = 'unturned'; Host = 'local'; Container = 'gsm-legacy'; Ports = @(); Password = 'Oud-Geheim1' }) }
        $rec = InModuleScope GameServerManager { Get-GsmServerRecord -Name 'legacy' }
        $rec.PasswordSet | Should -BeTrue
        Get-Content (Join-Path $env:GSM_HOME 'servers/legacy.json') -Raw | Should -Not -Match 'Oud-Geheim1'
    }

    It 'fills in {ServerName} in profile values' {
        InModuleScope GameServerManager { Expand-GsmProfileValue -Value 'Servers/{ServerName}/x' -ServerName 'abc' } | Should -Be 'Servers/abc/x'
    }

    It 'refuses a password for Minecraft before touching the host' {
        $pw = ConvertTo-SecureString 'abc' -AsPlainText -Force
        { New-GameServer -Name 'mcpw' -Game 'minecraft-java' -HostName 'local' -Password $pw } | Should -Throw '*ondersteunt geen serverwachtwoord*'
        Should -Invoke Invoke-GsmOnSingleHost -ModuleName GameServerManager -Times 0
    }

    It 'queues the whitelist of a new Minecraft server for when it is ready' {
        New-GameServer -Name 'friends' -Game 'minecraft-java' -HostName 'local' -Whitelist 'Steve', 'Alex' -NoStart | Out-Null
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'friends' }).PendingCommands |
            Should -Be @('whitelist add Steve', 'whitelist add Alex', 'whitelist on')
    }

    It 'points Minecraft users from a password to the whitelist, and refuses a whitelist for Unturned' {
        $pw = ConvertTo-SecureString 'abc' -AsPlainText -Force
        { New-GameServer -Name 'mcpw2' -Game 'minecraft-java' -HostName 'local' -Password $pw } | Should -Throw '*-Whitelist*'
        { New-GameServer -Name 'utwl' -Game 'unturned' -HostName 'local' -Whitelist 'Steve' } | Should -Throw '*geen whitelist*-Password*'
        { New-GameServer -Name 'badwl' -Game 'minecraft-java' -HostName 'local' -Whitelist 'no spaces allowed' } | Should -Throw '*Ongeldige spelersnaam*'
    }

    It 'refuses a password with spaces' {
        $pw = ConvertTo-SecureString 'met spatie' -AsPlainText -Force
        { New-GameServer -Name 'ut3' -Game 'unturned' -HostName 'local' -Password $pw } | Should -Throw '*Ongeldig wachtwoord*'
    }

    It 'writes an audit entry with the acting user' {
        Set-GsmAuditUser -UserName 'vriend1'
        New-GameServer -Name 'audited' -Game 'minecraft-java' -HostName 'local' -NoStart | Out-Null
        (Get-GsmLog -Server 'audited' | Where-Object action -eq 'NewServer').user | Should -Be 'vriend1'
        Set-GsmAuditUser -UserName ''
    }
}

Describe 'Start/Stop/Remove-GameServer' {
    BeforeAll {
        Get-ChildItem (Join-Path $env:GSM_HOME 'servers') -Filter *.json | Remove-Item
        Set-FakeHost
        New-GameServer -Name 'alpha' -Game 'minecraft-java' -HostName 'local' -NoStart | Out-Null
    }

    It 'start sets the desired state to Running' {
        Start-GameServer -Name 'alpha'
        (Get-GameServer -Name 'alpha').Status | Should -Be 'Running'
    }

    It 'stop sets the desired state to Stopped (so it is not seen as a crash)' {
        Get-GameServer -Name 'alpha' | Stop-GameServer
        (Get-GameServer -Name 'alpha').Status | Should -Be 'Stopped'
    }

    It 'reports failures per server without throwing for the others' {
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            [pscustomobject]@{ Host = 'local'; Success = $false; Output = $null; Error = 'docker down' }
        }
        Start-GameServer -Name 'alpha' -ErrorVariable err -ErrorAction SilentlyContinue
        "$err" | Should -BeLike '*docker down*'
    }

    It 'throws for an unknown server' {
        { Start-GameServer -Name 'ghost' } | Should -Throw '*Onbekende server*'
    }

    It 'refuses to start a server when the host has too little free RAM' {
        Set-FakeHost
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -ParameterFilter { $ScriptBlock.ToString() -eq $script:HS.Resources.ToString() } -MockWith {
            [pscustomobject]@{ Host = 'local'; Success = $true; Output = [pscustomobject]@{ FreeMemoryGB = 1; CpuCores = 4; FreeDiskGB = 100 }; Error = $null }
        }
        Start-GameServer -Name 'alpha' -ErrorVariable err -ErrorAction SilentlyContinue
        "$err" | Should -BeLike '*Onvoldoende RAM*1 GB vrij, 2 GB nodig*'
        (Get-GameServer -Name 'alpha').Status | Should -Be 'Stopped'
    }

    It 'records the stop before stopping, so the monitor never sees a crash' {
        Set-FakeHost
        Start-GameServer -Name 'alpha'
        $script:desiredWhileStopping = $null
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -ParameterFilter { $ScriptBlock.ToString() -eq $script:HS.StopContainer.ToString() } -MockWith {
            $script:desiredWhileStopping = (Get-Content (Join-Path $env:GSM_HOME 'servers/alpha.json') -Raw | ConvertFrom-Json).DesiredState
            [pscustomobject]@{ Host = 'local'; Success = $true; Output = $null; Error = $null }
        }
        Stop-GameServer -Name 'alpha'
        $script:desiredWhileStopping | Should -Be 'Stopped'
    }

    It 'refuses to remove a server on an unreachable host, unless -Force' {
        Add-GsmHost -Name 'gone' -Address '10.9.9.9' -Transport SSH | Out-Null
        InModuleScope GameServerManager { Save-GsmServerRecord -Record ([ordered]@{ Name = 'lost'; Game = 'minecraft-java'; Host = 'gone'; Container = 'gsm-lost'; Volume = 'gsm-lost-data'; Ports = @() }) }
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { throw "Host 'gone': timeout" }
        { Remove-GameServer -Name 'lost' -Confirm:$false } | Should -Throw '*-Force*'
        Remove-GameServer -Name 'lost' -Force -Confirm:$false -WarningAction SilentlyContinue
        InModuleScope GameServerManager { Get-GsmServerRecord -Name 'lost' } | Should -BeNullOrEmpty
        @(Get-GsmLog -Server 'lost' -Level WARNING | Where-Object result -eq 'Forced') | Should -HaveCount 1
        Remove-GsmHost -Name 'gone' -Confirm:$false
    }

    It 'remove keeps data with -KeepData and deletes the record' {
        Set-FakeHost
        Remove-GameServer -Name 'alpha' -KeepData -Confirm:$false
        Get-FakeCall | Should -Contain 'remove:False'
        { Get-GameServer -Name 'alpha' } | Should -Throw '*Onbekende server*'
    }
}

Describe 'Stopping a server that is still starting' {
    BeforeAll {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'slow'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-slow'; Ports = @(); DesiredState = 'Running' })
        }
    }
    It 'waits for the ready line before stopping' {
        $script:healthCalls = 0
        Mock Start-Sleep -ModuleName GameServerManager -MockWith { }
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $script:healthCalls++
            [pscustomobject]@{ Exists = $true; Running = $true; Ready = ($script:healthCalls -ge 3); ExitCode = 0 }
        }
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Host = 'local'; Success = $true; Output = $null; Error = $null } }
        Stop-GameServer -Name 'slow'
        $script:healthCalls | Should -Be 3
        Should -Invoke Invoke-GsmOnHost -ModuleName GameServerManager -Times 1 -Exactly
        (Get-GsmLog -Server 'slow' | Where-Object result -eq 'Waiting') | Should -Not -BeNullOrEmpty
    }
    It 'stops anyway after the timeout and logs a warning' {
        '{ "StopWaitForReadySeconds": 0 }' | Set-Content (Join-Path $env:GSM_HOME 'settings.json')
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Exists = $true; Running = $true; Ready = $false; ExitCode = 0 } }
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Host = 'local'; Success = $true; Output = $null; Error = $null } }
        Stop-GameServer -Name 'slow' -WarningAction SilentlyContinue
        Should -Invoke Invoke-GsmOnHost -ModuleName GameServerManager -Times 1 -Exactly
        (Get-GsmLog -Server 'slow' -Level WARNING | Select-Object -First 1).result | Should -Be 'Timeout'
        '{}' | Set-Content (Join-Path $env:GSM_HOME 'settings.json')
    }
}


Describe 'Steam login token (GSLT)' {
    BeforeEach {
        Get-ChildItem (Join-Path $env:GSM_HOME 'servers') -Filter *.json -ErrorAction SilentlyContinue | Remove-Item
        Set-FakeHost
        $script:tok = ConvertTo-SecureString '0123456789ABCDEF0123456789ABCDEF' -AsPlainText -Force
    }

    It 'writes the token into Commands.dat before the first start, never into the record or log' {
        New-GameServer -Name 'ut1' -Game 'unturned' -HostName 'local' -LoginToken $tok | Out-Null
        $calls = @(Get-FakeCall)
        $calls | Should -Contain 'config:Servers/Default/Server/Commands.dat|GSLT|0123456789ABCDEF0123456789ABCDEF'
        [array]::IndexOf($calls, 'config:Servers/Default/Server/Commands.dat|GSLT|0123456789ABCDEF0123456789ABCDEF') | Should -BeLessThan ([array]::IndexOf($calls, 'hostaction:local'))
        $json = Get-Content (Join-Path $env:GSM_HOME 'servers/ut1.json') -Raw
        $json | Should -Not -Match '0123456789ABCDEF'
        ($json | ConvertFrom-Json).LoginTokenSet | Should -BeTrue
        Get-ChildItem (Join-Path $env:GSM_HOME 'logs') -Recurse -File | Get-Content -Raw | Should -Not -Match '0123456789ABCDEF'
    }

    It 'refuses a token for games without one, and malformed tokens' {
        { New-GameServer -Name 'mc' -Game 'minecraft-java' -HostName 'local' -LoginToken $tok } | Should -Throw '*geen Steam login token*'
        $bad = ConvertTo-SecureString 'not a token!' -AsPlainText -Force
        { New-GameServer -Name 'ut2' -Game 'unturned' -HostName 'local' -LoginToken $bad } | Should -Throw '*Ongeldige login token*'
        Get-FakeCall | Should -Not -Contain 'create'
    }

    It 'sets a token later and restarts the server with -Restart' {
        New-GameServer -Name 'ut1' -Game 'unturned' -HostName 'local' | Out-Null
        Mock Stop-GameServer -ModuleName GameServerManager -MockWith { }
        Mock Start-GameServer -ModuleName GameServerManager -MockWith { }
        Set-GameServerLoginToken 'ut1' -LoginToken $tok -Restart
        Get-FakeCall | Should -Contain 'config:Servers/Default/Server/Commands.dat|GSLT|0123456789ABCDEF0123456789ABCDEF'
        Should -Invoke Stop-GameServer -ModuleName GameServerManager -Times 1 -Exactly
        Should -Invoke Start-GameServer -ModuleName GameServerManager -Times 1 -Exactly
        (Get-GameServerJoinInfo 'ut1').LoginTokenSet | Should -BeTrue
    }

    It 'removes the token with -Clear' {
        New-GameServer -Name 'ut1' -Game 'unturned' -HostName 'local' -LoginToken $tok -NoStart | Out-Null
        Set-GameServerLoginToken 'ut1' -Clear
        Get-FakeCall | Should -Contain 'unconfig:Servers/Default/Server/Commands.dat|GSLT'
        (Get-GameServerJoinInfo 'ut1').LoginTokenSet | Should -BeFalse
    }
}

Describe 'Get-GameServerJoinInfo' {
    BeforeEach {
        Get-ChildItem (Join-Path $env:GSM_HOME 'servers') -Filter *.json -ErrorAction SilentlyContinue | Remove-Item
        Set-FakeHost
    }

    It 'shows the LAN address, Server Code and that Internet play needs a token' {
        New-GameServer -Name 'ut1' -Game 'unturned' -HostName 'local' | Out-Null
        $j = Get-GameServerJoinInfo 'ut1'
        $j.Addresses | Should -Be '192.168.1.50:27015'
        $j.ServerCode | Should -Be '90297633548510233'
        $j.LoginTokenSet | Should -BeFalse
        ($j.Notes.Message -join ' ') | Should -Match 'alleen spelers in hetzelfde netwerk'
        ($j.Notes | Where-Object Help -eq 'gslt').Level | Should -Be 'warning'
    }

    It 'reports an invalid token when Steam refuses it' {
        $tok = ConvertTo-SecureString '0123456789ABCDEF0123456789ABCDEF' -AsPlainText -Force
        New-GameServer -Name 'ut1' -Game 'unturned' -HostName 'local' -LoginToken $tok | Out-Null
        $script:FakeHost.Code = $null
        $script:FakeHost.TokenError = 'GSLT) is invalid'
        $j = Get-GameServerJoinInfo 'ut1'
        $j.LoginTokenValid | Should -BeFalse
        ($j.Notes.Message -join ' ') | Should -Match 'ongeldig'
        @($j.Notes | Where-Object Level -eq 'error') | Should -HaveCount 1
    }

    It 'tells Minecraft players to use port forwarding or a VPN' {
        $j = New-GameServer -Name 'mc' -Game 'minecraft-java' -HostName 'local' | Get-GameServerJoinInfo
        $j.ServerCode | Should -BeNullOrEmpty
        ($j.Notes.Message -join ' ') | Should -Match 'port forwarding van TCP 25566'
    }
}

Describe 'Repair-GameServer' {
    BeforeEach {
        Get-ChildItem (Join-Path $env:GSM_HOME 'servers') -Filter *.json -ErrorAction SilentlyContinue | Remove-Item
        Set-FakeHost
    }

    It 'creates the container again with the same version and keeps the data' {
        New-GameServer -Name 'mc' -Game 'minecraft-java' -HostName 'local' -GameVersion '1.20.1' | Out-Null
        $script:FakeHost.Calls.Clear()
        Repair-GameServer -Name 'mc' -Confirm:$false | Out-Null
        Get-FakeCall | Should -Contain 'remove:False'
        Get-FakeCall | Should -Contain 'create'
        (Get-FakeSpec).Environment.VERSION | Should -Be '1.20.1'
    }

    It 'asks for a version when an old server has none and it cannot be read from the log' {
        InModuleScope GameServerManager { Save-GsmServerRecord -Record ([ordered]@{ Name = 'oldmc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-oldmc'; Volume = 'gsm-oldmc-data'; Ports = @(); MemoryGB = 2; DesiredState = 'Stopped' }) }
        { Repair-GameServer -Name 'oldmc' -Confirm:$false } | Should -Throw '*-GameVersion*'
        Repair-GameServer -Name 'oldmc' -GameVersion '1.19.4' -Confirm:$false | Out-Null
        (Get-FakeSpec).Environment.VERSION | Should -Be '1.19.4'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'oldmc' }).GameVersion | Should -Be '1.19.4'
    }
}

Describe 'Update-GameServer' {
    BeforeEach {
        Get-ChildItem (Join-Path $env:GSM_HOME 'servers') -Filter *.json -ErrorAction SilentlyContinue | Remove-Item
        Set-FakeHost
        Mock Backup-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'mc-20260101-000000-pre-update.tar.gz' } }
        Mock Restore-GameServer -ModuleName GameServerManager -MockWith { }
        New-GameServer -Name 'mc' -Game 'minecraft-java' -HostName 'local' -GameVersion '1.20.1' | Out-Null
    }

    It 'makes a backup, then runs the newest version' {
        Mock Wait-GsmServerHealthy -ModuleName GameServerManager -MockWith { $true }
        (Update-GameServer -Name 'mc' -Confirm:$false).GameVersion | Should -Be '1.21.4'
        Should -Invoke Backup-GameServer -ModuleName GameServerManager -Times 1 -ParameterFilter { $Label -eq 'pre-update' }
        (Get-FakeSpec).Environment.VERSION | Should -Be '1.21.4'
        Should -Invoke Restore-GameServer -ModuleName GameServerManager -Times 0
    }

    It 'goes back to the old version and the backup when the new version does not start' {
        Mock Wait-GsmServerHealthy -ModuleName GameServerManager -MockWith { $false }
        { Update-GameServer -Name 'mc' -Version '1.21.4' -Confirm:$false } | Should -Throw '*Teruggezet naar versie 1.20.1*'
        (Get-FakeSpec).Environment.VERSION | Should -Be '1.20.1'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).GameVersion | Should -Be '1.20.1'
        Should -Invoke Restore-GameServer -ModuleName GameServerManager -Times 1 -ParameterFilter { $Backup -eq 'mc-20260101-000000-pre-update.tar.gz' }
    }

    It 'does nothing when the server already runs that version' {
        Update-GameServer -Name 'mc' -Version '1.20.1' -Confirm:$false | Out-Null
        Should -Invoke Backup-GameServer -ModuleName GameServerManager -Times 0
    }
}
