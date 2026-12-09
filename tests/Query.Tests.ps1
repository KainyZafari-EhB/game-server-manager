# Steam server query (A2S_INFO): reading answers, the host script over real UDP (against a small
# fake server in this test), the cmdlet, and what the monitor does with the answer.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    # A Minecraft server that becomes ready gets its item list made in the container: not in unit tests.
    Mock Get-GameServerCatalog -ModuleName GameServerManager -MockWith { }

    # An A2S_INFO answer as a real server sends it.
    function New-A2SInfo {
        param([string]$Name = 'Mijn server', [string]$Map = 'PEI', [int]$Players = 2, [int]$Max = 24, [bool]$Password = $true)
        $b = [System.Collections.Generic.List[byte]]::new()
        $b.AddRange([byte[]](0xFF, 0xFF, 0xFF, 0xFF, 0x49, 0x11))
        foreach ($s in $Name, $Map, 'unturned', 'Unturned') { $b.AddRange([Text.Encoding]::UTF8.GetBytes($s)); $b.Add(0) }
        $b.AddRange([byte[]](0x12, 0x34, $Players, $Max, 0, [byte][char]'d', [byte][char]'l', [byte]$Password, 1))
        $b.AddRange([Text.Encoding]::ASCII.GetBytes("1.0`0"))
        , $b.ToArray()
    }

    # Fake game server on a free UDP port: first answers with a challenge (like newer Steam
    # servers), then with the info, but only if the challenge came back.
    function Start-FakeA2SServer {
        $udp = [System.Net.Sockets.UdpClient]::new([System.Net.IPEndPoint]::new([System.Net.IPAddress]::Loopback, 0))
        $port = $udp.Client.LocalEndPoint.Port
        $info = New-A2SInfo
        $job = Start-ThreadJob -ArgumentList $udp, $info -ScriptBlock {
            param($udp, $info)
            $challenge = [byte[]](0xFF, 0xFF, 0xFF, 0xFF, 0x41, 9, 8, 7, 6)
            for ($n = 0; $n -lt 20; $n++) {
                $ep = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
                $req = $udp.Receive([ref]$ep)
                $answer = if ($req.Length -ge 4 -and ($req[-4..-1] -join ',') -eq '9,8,7,6') { $info } else { $challenge }
                $null = $udp.Send($answer, $answer.Length, $ep)
            }
        }
        [pscustomobject]@{ Port = $port; Udp = $udp; Job = $job }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'ConvertFrom-GsmA2SInfo' {
    It 'reads name, map, players and password' {
        $i = InModuleScope GameServerManager -Parameters @{ D = (New-A2SInfo -Name 'Vrienden' -Players 3 -Max 16 -Password $false) } { ConvertFrom-GsmA2SInfo -Data $D }
        $i.ServerName | Should -Be 'Vrienden'
        $i.Map | Should -Be 'PEI'
        $i.Players | Should -Be 3
        $i.MaxPlayers | Should -Be 16
        $i.PasswordRequired | Should -BeFalse
    }
    It 'refuses other answers and cut-off answers' {
        { InModuleScope GameServerManager { ConvertFrom-GsmA2SInfo -Data ([byte[]](0xFF, 0xFF, 0xFF, 0xFF, 0x41, 1, 2, 3, 4)) } } | Should -Throw '*type 0x41*'
        { InModuleScope GameServerManager { ConvertFrom-GsmA2SInfo -Data ([byte[]](1, 2, 3, 4, 5, 6)) } } | Should -Throw '*Geen geldig antwoord*'
        $cut = (New-A2SInfo)[0..12]
        { InModuleScope GameServerManager -Parameters @{ D = [byte[]]$cut } { ConvertFrom-GsmA2SInfo -Data $D } } | Should -Throw '*Onvolledig*'
    }
}

Describe 'HostScript.SteamQuery over real UDP' {
    It 'asks again with the challenge and returns the answer' {
        $fake = Start-FakeA2SServer
        try {
            $r = & $HS.SteamQuery ([int[]]@($fake.Port)) 2000
            $r.Error | Should -BeNullOrEmpty
            $info = InModuleScope GameServerManager -Parameters @{ R = $r.Response } { ConvertFrom-GsmA2SInfo -Data ([Convert]::FromBase64String($R)) }
            $info.ServerName | Should -Be 'Mijn server'
            $r.Milliseconds | Should -BeLessThan 2000
        }
        finally { $fake.Udp.Close(); $fake.Job | Remove-Job -Force }
    }
    It 'reports an error per port when nothing answers' {
        $free = [System.Net.Sockets.UdpClient]::new(0); $port = $free.Client.LocalEndPoint.Port; $free.Close()
        $r = & $HS.SteamQuery ([int[]]@($port)) 300
        $r.Response | Should -BeNullOrEmpty
        $r.Error | Should -Not -BeNullOrEmpty
    }
}

Describe 'Get-GsmQueryPort and ConvertTo-GsmQueryResult' {
    It 'finds the host port of the profile''s query port' {
        $p = InModuleScope GameServerManager {
            $rec = [pscustomobject]@{ Ports = @([pscustomobject]@{ Name = 'game'; HostPort = 27020 }, [pscustomobject]@{ Name = 'traffic'; HostPort = 27021 }) }
            Get-GsmQueryPort -Record $rec -GameProfile (Get-GameProfile -Id unturned)
        }
        $p | Should -Be 27020
    }
    It 'is empty for a game without query' {
        InModuleScope GameServerManager { Get-GsmQueryPort -Record ([pscustomobject]@{ Ports = @() }) -GameProfile (Get-GameProfile -Id minecraft-java) } | Should -BeNullOrEmpty
    }
    It 'turns an answer into a result, and a broken answer into an error' {
        $ok = InModuleScope GameServerManager -Parameters @{ B = [Convert]::ToBase64String((New-A2SInfo)) } {
            ConvertTo-GsmQueryResult -Server 'ut' -HostName 'local' -Raw ([pscustomobject]@{ Port = 1; Response = $B; Milliseconds = 5; Error = $null })
        }
        $ok.Responding | Should -BeTrue
        $ok.Players | Should -Be 2
        $bad = InModuleScope GameServerManager { ConvertTo-GsmQueryResult -Server 'ut' -Raw ([pscustomobject]@{ Port = 1; Response = 'AQID'; Milliseconds = 5; Error = $null }) }
        $bad.Responding | Should -BeFalse
        $bad.Error | Should -BeLike '*Geen geldig antwoord*'
        (InModuleScope GameServerManager { ConvertTo-GsmQueryResult -Server 'ut' -Raw ([pscustomobject]@{ Port = 1; Response = $null; Milliseconds = $null; Error = $null }) }).Error | Should -Be 'Geen antwoord.'
    }
}

Describe 'Test-GameServerQuery' {
    BeforeAll {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Container = 'gsm-ut'; DesiredState = 'Running'
                Ports = @(@{ Name = 'game'; HostPort = 27015; ContainerPort = 27015; Protocol = 'udp' }, @{ Name = 'traffic'; HostPort = 27016; ContainerPort = 27016; Protocol = 'udp' }) })
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; DesiredState = 'Running'
                Ports = @(@{ Name = 'game'; HostPort = 25565; ContainerPort = 25565; Protocol = 'tcp' }) })
        }
    }
    It 'asks the game port on the server''s host' {
        $script:b = [Convert]::ToBase64String((New-A2SInfo))
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Port = $ArgumentList[0][0]; Response = $script:b; Milliseconds = 4; Error = $null } }
        $r = Test-GameServerQuery -Name 'ut'
        $r.Responding | Should -BeTrue
        $r.Port | Should -Be 27015
        $r.PasswordRequired | Should -BeTrue
    }
    It 'refuses a game without query' {
        { Test-GameServerQuery -Name 'mc' } | Should -Throw '*geen Steam-query*'
    }
    It 'counts the query in Test-GameServerHealth' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            if ($ScriptBlock.ToString() -eq $script:HS.Health.ToString()) { [pscustomobject]@{ Exists = $true; Running = $true; Ready = $true; ExitCode = 0 } }
            else { [pscustomobject]@{ Port = 27015; Response = $null; Milliseconds = $null; Error = 'timeout' } }
        }
        $h = Test-GameServerHealth -Name 'ut'
        $h.Ready | Should -BeTrue
        $h.QueryOk | Should -BeFalse
        $h.Healthy | Should -BeFalse
    }
}

Describe 'Monitor decision with the Steam query' {
    BeforeAll {
        function Get-QDecision { param($Ok, [int]$Failures = 0, $Attempts = @())
            InModuleScope GameServerManager -Parameters @{ O = $Ok; F = $Failures; A = $Attempts } {
                $rec = [pscustomobject]@{ DesiredState = 'Running'; RestartAttempts = $A; RecoveryFailed = $false }
                $st = [pscustomobject]@{ Exists = $true; Running = $true; Ready = $true; ExitCode = 0; UptimeSeconds = 100; StartedAt = 's' }
                Get-GsmMonitorDecision -Record $rec -State $st -QueryOk $O -QueryFailures $F -QueryWarnAfter 2 -QueryRestartAfter 4 -MaxAttempts 3 -Now ([datetime]'2026-12-09 12:00')
            }
        }
    }
    It 'is Healthy when the query answers, and forgets earlier failures' {
        $d = Get-QDecision $true 3
        $d.Status | Should -Be 'Healthy'; $d.QueryFailures | Should -Be 0
    }
    It 'is Healthy without query (Minecraft)' {
        (Get-QDecision $null).Status | Should -Be 'Healthy'
    }
    It 'gives the first unanswered query some grace (the port opens after the ready line)' {
        $d = Get-QDecision $false 0
        $d.Status | Should -Be 'Healthy'; $d.QueryFailures | Should -Be 1
    }
    It 'is Unresponsive after a few rounds without answer, without restarting yet' {
        $d = Get-QDecision $false 1
        $d.Status | Should -Be 'Unresponsive'; $d.Action | Should -Be 'None'; $d.QueryFailures | Should -Be 2
    }
    It 'restarts after more rounds without answer, as a restart attempt' {
        $d = Get-QDecision $false 3
        $d.Action | Should -Be 'Restart'
        $d.Attempts | Should -HaveCount 1
        $d.QueryFailures | Should -Be 0
        $d.Message | Should -BeLike '*Steam-query*1/3*'
    }
    It 'stops restarting once the restart limit is reached' {
        $recent = @([datetime]'2026-12-09 11:50', [datetime]'2026-12-09 11:55', [datetime]'2026-12-09 11:58')
        $d = Get-QDecision $false 3 $recent
        $d.Status | Should -Be 'Unresponsive'; $d.Action | Should -Be 'None'
        $d.Message | Should -BeLike '*manuele actie*'
    }
}

Describe 'Invoke-GameServerMonitor with the Steam query' {
    BeforeEach {
        InModuleScope GameServerManager {
            Get-ChildItem (Get-GsmPath -Name Servers) -Filter *.json | Remove-Item
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Container = 'gsm-ut'; DesiredState = 'Running'; QueryFailures = 4
                Ports = @(@{ Name = 'game'; HostPort = 27015; ContainerPort = 27015; Protocol = 'udp' }) })
        }
        $script:actions = [System.Collections.Generic.List[string]]::new()
        $script:answer = $null
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            $script:actions.Add($kind)
            $out = switch ($kind) {
                'MonitorState' { [pscustomobject]@{ Container = 'gsm-ut'; Exists = $true; Running = $true; Ready = $true; ExitCode = 0; StartedAt = 's1'; UptimeSeconds = 500 } }
                'SteamQuery' { [pscustomobject]@{ Port = 27015; Response = $script:answer; Milliseconds = 3; Error = $(if ($script:answer) { $null } else { 'timeout' }) } }
                'Health' { [pscustomobject]@{ Exists = $true; Running = $false; Ready = $false; ExitCode = 0 } }
            }
            [pscustomobject]@{ Host = 'local'; Success = $true; Output = $out; Error = $null }
        }
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Exists = $true; Running = $false; Ready = $false; ExitCode = 0 } }
    }
    It 'stores the players of a server that answers' {
        $script:answer = [Convert]::ToBase64String((New-A2SInfo -Players 5 -Max 24))
        $r = Invoke-GameServerMonitor
        $r.Status | Should -Be 'Healthy'
        $r.Players | Should -Be 5
        $rec = InModuleScope GameServerManager { Get-GsmServerRecord -Name 'ut' }
        $rec.QueryFailures | Should -Be 0
        $rec.LastQuery.Players | Should -Be 5
    }
    It 'restarts (stop and start) a server that keeps not answering' {
        $r = Invoke-GameServerMonitor -WarningAction SilentlyContinue
        $r.Status | Should -Be 'Unresponsive'
        $r.Action | Should -Be 'Restart'
        $script:actions | Should -Contain 'StopContainer'
        $script:actions | Should -Contain 'StartContainer'
        $script:actions.IndexOf('StopContainer') | Should -BeLessThan $script:actions.IndexOf('StartContainer')
        (Get-GsmLog -Server 'ut' | Where-Object result -eq 'Restarting' | Select-Object -First 1).message | Should -BeLike '*Steam-query*'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'ut' }).LastStartedBy | Should -Be 'monitor'
    }
}

Describe 'Profile check for Query' {
    It 'rejects an unknown protocol and a port name that does not exist' {
        $p = @{ Id = 'x'; DisplayName = 'X'; Image = 'x'; DataPath = '/d'; ReadyPattern = 'r'; Query = @{ Protocol = 'GameSpy'; Port = 'query' }
                Ports = @(@{ Name = 'game'; ContainerPort = 1; Protocol = 'udp'; DefaultHostPort = 1 }); MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 } }
        $problems = InModuleScope GameServerManager -Parameters @{ P = $p } { Test-GsmGameProfile -GameProfile $P }
        $problems | Should -Contain "Query: Protocol moet 'A2S' zijn"
        $problems | Should -Contain "Query: Port 'query' is geen poortnaam van het profiel"
    }
}
