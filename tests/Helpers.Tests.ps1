# Direct unit tests for the internal helper functions (Private/*.ps1). Most of them are also used
# by the public cmdlets and tested through those, but here each one is checked on its own,
# including edge cases.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    function Get-HostScriptKind { param($ScriptBlock) $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() } }

    function Save-TestRecord {
        param([string]$Name, [string]$Game, [string]$DesiredState = 'Running')
        InModuleScope GameServerManager -Parameters @{ N = $Name; G = $Game; D = $DesiredState } {
            Save-GsmServerRecord -Record ([ordered]@{ Name = $N; Game = $G; Host = 'local'; Container = "gsm-$N"; Volume = "gsm-$N-data"; Ports = @()
                DesiredState = $D; RestartAttempts = @('x'); RecoveryFailed = $true })
        }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Names and simple checks' {
    It 'names containers and volumes after the server' {
        InModuleScope GameServerManager {
            Get-GsmContainerName 'survival' | Should -Be 'gsm-survival'
            Get-GsmVolumeName 'survival' | Should -Be 'gsm-survival-data'
        }
    }

    It 'recognises local addresses' -TestCases @(
        @{ Address = 'localhost'; Local = $true }, @{ Address = '127.0.0.1'; Local = $true }, @{ Address = '::1'; Local = $true }
        @{ Address = '.'; Local = $true }, @{ Address = '192.168.0.10'; Local = $false }, @{ Address = 'pc-van-jan'; Local = $false }
    ) {
        InModuleScope GameServerManager -Parameters @{ A = $Address } { Test-GsmLocalAddress $A } | Should -Be $Local
    }

    It 'accepts passwords without spaces or quotes, up to 64 characters' -TestCases @(
        @{ Value = 'Geheim123!'; Ok = $true }, @{ Value = 'a'; Ok = $true }, @{ Value = ('x' * 64); Ok = $true }
        @{ Value = ('x' * 65); Ok = $false }, @{ Value = 'met spatie'; Ok = $false }, @{ Value = 'aan"hal'; Ok = $false }
        @{ Value = "aan'hal"; Ok = $false }, @{ Value = ''; Ok = $false }, @{ Value = "twee`nregels"; Ok = $false }
    ) {
        InModuleScope GameServerManager -Parameters @{ V = $Value } { Test-GsmPasswordValue $V } | Should -Be $Ok
    }

    It 'accepts Steam login tokens of 16-64 letters and digits' -TestCases @(
        @{ Value = '0123456789ABCDEF0123456789abcdef'; Ok = $true }, @{ Value = ('a' * 16); Ok = $true }
        @{ Value = ('a' * 15); Ok = $false }, @{ Value = ('a' * 65); Ok = $false }
        @{ Value = 'abc-def-0123456789'; Ok = $false }, @{ Value = ''; Ok = $false }
    ) {
        InModuleScope GameServerManager -Parameters @{ V = $Value } { Test-GsmLoginTokenValue $V } | Should -Be $Ok
    }
}

Describe 'Get-GsmOptional (optional profile keys under StrictMode)' {
    It 'reads hashtables and objects and gives $null for missing keys or no object' {
        InModuleScope GameServerManager {
            Get-GsmOptional @{ A = 1 } 'A' | Should -Be 1
            Get-GsmOptional @{ A = 1 } 'B' | Should -BeNullOrEmpty
            Get-GsmOptional ([pscustomobject]@{ A = 2 }) 'A' | Should -Be 2
            Get-GsmOptional ([pscustomobject]@{ A = 2 }) 'B' | Should -BeNullOrEmpty
            Get-GsmOptional $null 'A' | Should -BeNullOrEmpty
        }
    }
}

Describe 'Configuration helpers' {
    It 'adds missing default keys, also nested, without overwriting set values' {
        InModuleScope GameServerManager {
            $t = @{ A = 1; Sub = @{ X = 'mine' } }
            $r = Merge-GsmHashtable -Target $t -Defaults @{ A = 9; B = 2; Sub = @{ X = 'default'; Y = 'new' } }
            $r.A | Should -Be 1
            $r.B | Should -Be 2
            $r.Sub.X | Should -Be 'mine'
            $r.Sub.Y | Should -Be 'new'
        }
    }

    It 'puts the config in GSM_HOME, else in the XDG folder, else in ~/.config (Linux)' {
        $saved = $env:GSM_HOME, $env:XDG_CONFIG_HOME
        try {
            InModuleScope GameServerManager { Get-GsmConfigRoot } | Should -Be $env:GSM_HOME
            if (-not $IsWindows) {
                $env:GSM_HOME = $null; $env:XDG_CONFIG_HOME = '/tmp/xdg-test'
                InModuleScope GameServerManager { Get-GsmConfigRoot } | Should -Be '/tmp/xdg-test/gameservermanager'
                $env:XDG_CONFIG_HOME = $null
                InModuleScope GameServerManager { Get-GsmConfigRoot } | Should -Be (Join-Path $HOME '.config' 'gameservermanager')
            }
        }
        finally { $env:GSM_HOME, $env:XDG_CONFIG_HOME = $saved }
    }
}

Describe 'Host rows from the CSV' {
    It 'chooses the transport: given, local, or WinRM by default' {
        InModuleScope GameServerManager {
            (ConvertTo-GsmHost ([pscustomobject]@{ Name = 'a'; Address = 'localhost' })).Transport | Should -Be 'Local'
            (ConvertTo-GsmHost ([pscustomobject]@{ Name = 'b'; Address = '10.0.0.5' })).Transport | Should -Be 'WinRM'
            (ConvertTo-GsmHost ([pscustomobject]@{ Name = 'c'; Address = '10.0.0.6'; Transport = 'SSH'; User = 'kz'; Port = '2222'; KeyFile = '~/.ssh/id' })) |
                Should -Not -BeNullOrEmpty
        }
    }

    It 'fills missing optional columns with empty values (older CSV files)' {
        InModuleScope GameServerManager {
            $h = ConvertTo-GsmHost ([pscustomobject]@{ Name = 'old'; Address = '10.0.0.7' })
            $h.User | Should -Be ''
            $h.Port | Should -Be ''
            $h.KeyFile | Should -Be ''
            $h.PSObject.TypeNames | Should -Contain 'Gsm.Host'
            $ssh = ConvertTo-GsmHost ([pscustomobject]@{ Name = 'c'; Address = '10.0.0.6'; Transport = 'SSH'; User = 'kz'; Port = '2222'; KeyFile = 'k' })
            $ssh.Transport | Should -Be 'SSH'
            $ssh.User | Should -Be 'kz'
            $ssh.Port | Should -Be '2222'
        }
    }
}

Describe 'Profile helpers' {
    It 'backs up the profile paths, or the whole volume when a profile names none' {
        InModuleScope GameServerManager {
            (Get-GsmBackupPath -GameProfile (Get-GameProfile -Id unturned)) -join ',' | Should -Be 'Servers'
            (Get-GsmBackupPath -GameProfile (Get-GameProfile -Id minecraft-java)) -contains 'world' | Should -BeTrue
            $none = [pscustomobject]@{ Id = 'x' }
            Get-GsmBackupPath -GameProfile $none | Should -Be @('.')
        }
    }

    It 'knows which games have a console, its command prefix and named commands' {
        InModuleScope GameServerManager {
            $mc = Get-GameProfile -Id minecraft-java
            Get-GsmConsoleMethod -GameProfile $mc | Should -Be 'Exec'
            Get-GsmConsolePrefix -GameProfile $mc | Should -Be @('rcon-cli')
            Get-GsmProfileCommand -GameProfile $mc -Key 'Save' | Should -Be 'save-all flush'
            Get-GsmProfileCommand -GameProfile $mc -Key 'NoSuchCommand' | Should -BeNullOrEmpty
            $none = [pscustomobject]@{ Id = 'x'; Commands = @{ Save = 'save' } }
            Get-GsmConsoleMethod -GameProfile $none | Should -BeNullOrEmpty
            Get-GsmConsolePrefix -GameProfile $none | Should -BeNullOrEmpty
            Get-GsmProfileCommand -GameProfile $none -Key 'Save' | Should -BeNullOrEmpty   # no console, so no commands
        }
    }
}

Describe 'Invoke-GsmConsoleCommand' {
    BeforeEach {
        $script:Exec = $null
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            if ((Get-HostScriptKind $ScriptBlock) -eq 'ExecCommand') { $script:Exec = $ArgumentList; 'answer' } else { throw 'unexpected' }
        }
    }

    It 'sends Minecraft commands through rcon-cli without waiting' {
        InModuleScope GameServerManager {
            Invoke-GsmConsoleCommand -Record ([pscustomobject]@{ Host = 'local'; Container = 'gsm-mc'; Game = 'minecraft-java' }) -GameProfile (Get-GameProfile -Id minecraft-java) -Command 'list'
        } | Should -Be 'answer'
        $script:Exec[0] | Should -Be 'gsm-mc'
        $script:Exec[1] | Should -Be @('rcon-cli')
        $script:Exec[2] | Should -Be 'list'
        $script:Exec[3] | Should -Be 0
    }

    It 'waits for the answer of Unturned, which writes it to its log' {
        InModuleScope GameServerManager {
            Invoke-GsmConsoleCommand -Record ([pscustomobject]@{ Host = 'local'; Container = 'gsm-ut'; Game = 'unturned' }) -GameProfile (Get-GameProfile -Id unturned) -Command 'players' | Out-Null
        }
        $script:Exec[3] | Should -BeGreaterThan 0
    }

    It 'refuses a game without console support' {
        { InModuleScope GameServerManager {
            Invoke-GsmConsoleCommand -Record ([pscustomobject]@{ Host = 'local'; Container = 'x'; Game = 'nogame' }) -GameProfile ([pscustomobject]@{ Id = 'nogame' }) -Command 'x'
        } } | Should -Throw '*ondersteunt (nog) geen console*'
    }
}

Describe 'Waiting and stopping' {
    BeforeEach {
        $script:Health = [System.Collections.Generic.Queue[object]]::new()
        $script:Sent = [System.Collections.Generic.List[string]]::new()
        Mock Start-Sleep -ModuleName GameServerManager -MockWith { }
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            switch (Get-HostScriptKind $ScriptBlock) {
                'Health' { if ($script:Health.Count -gt 1) { $script:Health.Dequeue() } else { $script:Health.Peek() } }
                'ExecCommand' { if ($script:ExecFails) { throw 'container weg' }; $script:Sent.Add($ArgumentList[2]); '' }
                default { throw "unexpected $_" }
            }
        }
        $script:ExecFails = $false
        function Add-Health { param([bool]$Running, [bool]$Ready) $script:Health.Enqueue([pscustomobject]@{ Exists = $true; Running = $Running; Ready = $Ready; ExitCode = 0 }) }
    }

    It 'Wait-GsmServerReady returns once the ready line is there, and logs the wait once' {
        Save-TestRecord -Name 'w1' -Game 'minecraft-java'
        Add-Health $true $false; Add-Health $true $false; Add-Health $true $true
        InModuleScope GameServerManager { Wait-GsmServerReady -Record (Get-GsmServerRecord -Name 'w1') -TimeoutSeconds 60 }
        @(Get-GsmLog -Server 'w1' | Where-Object result -eq 'Waiting').Count | Should -Be 1
        $script:Health.Count | Should -Be 1
    }

    It 'Wait-GsmServerReady gives up after the timeout with a warning' {
        Save-TestRecord -Name 'w2' -Game 'minecraft-java'
        Add-Health $true $false
        InModuleScope GameServerManager { Wait-GsmServerReady -Record (Get-GsmServerRecord -Name 'w2') -TimeoutSeconds 0 }
        (Get-GsmLog -Server 'w2' -Level WARNING | Select-Object -First 1).result | Should -Be 'Timeout'
    }

    It 'Wait-GsmServerReady does not wait for a server that is not running' {
        Save-TestRecord -Name 'w3' -Game 'minecraft-java'
        Add-Health $false $false
        InModuleScope GameServerManager { Wait-GsmServerReady -Record (Get-GsmServerRecord -Name 'w3') -TimeoutSeconds 60 }
        Get-GsmLog -Server 'w3' | Should -BeNullOrEmpty
    }

    It 'Invoke-GsmStopCommand asks Unturned to shut down and waits until it exited' {
        Save-TestRecord -Name 's1' -Game 'unturned'
        Add-Health $true $true; Add-Health $true $true; Add-Health $false $false
        InModuleScope GameServerManager { Invoke-GsmStopCommand -Record (Get-GsmServerRecord -Name 's1') -TimeoutSeconds 30 }
        $script:Sent | Should -Be @('shutdown')
        Get-GsmLog -Server 's1' -Level WARNING | Should -BeNullOrEmpty
    }

    It 'Invoke-GsmStopCommand warns when the server does not exit in time' {
        Save-TestRecord -Name 's2' -Game 'unturned'
        Add-Health $true $true
        InModuleScope GameServerManager { Invoke-GsmStopCommand -Record (Get-GsmServerRecord -Name 's2') -TimeoutSeconds 0 }
        (Get-GsmLog -Server 's2' -Level WARNING | Select-Object -First 1).result | Should -Be 'Timeout'
    }

    It 'Invoke-GsmStopCommand falls back to a normal stop when the command cannot be sent' {
        Save-TestRecord -Name 's3' -Game 'unturned'
        Add-Health $true $true
        $script:ExecFails = $true
        InModuleScope GameServerManager { Invoke-GsmStopCommand -Record (Get-GsmServerRecord -Name 's3') }
        (Get-GsmLog -Server 's3' -Level WARNING | Select-Object -First 1).result | Should -Be 'Failed'
    }

    It 'Invoke-GsmStopCommand does nothing for games without a stop command (Minecraft)' {
        Save-TestRecord -Name 's4' -Game 'minecraft-java'
        Add-Health $true $true
        InModuleScope GameServerManager { Invoke-GsmStopCommand -Record (Get-GsmServerRecord -Name 's4') }
        $script:Sent | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-GsmServerAction (shared start/stop)' {
    BeforeEach {
        $script:Fail = @()
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            foreach ($h in $GsmHost) {
                $containers = @($ArgumentMap[$h.Name][0])
                $bad = @($containers | Where-Object { $_ -in $script:Fail })
                [pscustomobject]@{ Host = $h.Name; Success = -not $bad.Count; Output = $null; Error = $(if ($bad.Count) { 'docker start mislukt' } else { $null }) }
            }
        }
    }

    It 'starts several servers in one call, marks them Running and clears the crash history of a manual start' {
        Save-TestRecord -Name 'a1' -Game 'minecraft-java' -DesiredState 'Stopped'
        Save-TestRecord -Name 'a2' -Game 'minecraft-java' -DesiredState 'Stopped'
        InModuleScope GameServerManager { Invoke-GsmServerAction -Name 'a1', 'a2' -Action Start }
        Should -Invoke Invoke-GsmOnHost -ModuleName GameServerManager -Times 1 -Exactly
        foreach ($n in 'a1', 'a2') {
            $r = InModuleScope GameServerManager -Parameters @{ N = $n } { Get-GsmServerRecord -Name $N }
            $r.DesiredState | Should -Be 'Running'
            $r.LastStartedBy | Should -Be 'user'
            @($r.RestartAttempts).Count | Should -Be 0
            $r.RecoveryFailed | Should -BeFalse
        }
    }

    It 'keeps the crash history when the monitor restarts a server' {
        Save-TestRecord -Name 'a3' -Game 'minecraft-java' -DesiredState 'Running'
        InModuleScope GameServerManager { Invoke-GsmServerAction -Name 'a3' -Action Start -StartedBy 'monitor' }
        $r = InModuleScope GameServerManager { Get-GsmServerRecord -Name 'a3' }
        $r.LastStartedBy | Should -Be 'monitor'
        @($r.RestartAttempts).Count | Should -Be 1
    }

    It 'reports a failure as an error, logs it and leaves the desired state alone' {
        Save-TestRecord -Name 'a4' -Game 'minecraft-java' -DesiredState 'Stopped'
        $script:Fail = @('gsm-a4')
        { InModuleScope GameServerManager { Invoke-GsmServerAction -Name 'a4' -Action Start -ErrorAction Stop } } | Should -Throw '*Start mislukt voor: a4*'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'a4' }).DesiredState | Should -Be 'Stopped'
        (Get-GsmLog -Server 'a4' -Level ERROR | Select-Object -First 1).message | Should -BeLike '*docker start mislukt*'
    }

    It 'throws for an unknown server before touching any host' {
        { InModuleScope GameServerManager { Invoke-GsmServerAction -Name 'bestaat-niet' -Action Start } } | Should -Throw "*Onbekende server 'bestaat-niet'*"
        Should -Invoke Invoke-GsmOnHost -ModuleName GameServerManager -Times 0 -Exactly
    }
}

Describe 'ConvertTo-GsmReportHtml' {
    It 'shows each server, marks problems red, lists errors and encodes text' {
        $html = InModuleScope GameServerManager {
            ConvertTo-GsmReportHtml -Data ([pscustomobject]@{
                Host = 'pc<1>'; Date = [datetime]'2026-12-01'
                Servers = @(
                    [pscustomobject]@{ Server = 'goed'; UptimePercent = 100; Crashes = 0; Restarts = 0; GaveUp = $false; BackupsOk = 4; BackupsFailed = 0 }
                    [pscustomobject]@{ Server = 'slecht'; UptimePercent = 50.5; Crashes = 3; Restarts = 3; GaveUp = $true; BackupsOk = 0; BackupsFailed = 1 }
                    [pscustomobject]@{ Server = 'nooit'; UptimePercent = $null; Crashes = 0; Restarts = 0; GaveUp = $false; BackupsOk = 0; BackupsFailed = 0 })
                Errors = @([pscustomobject]@{ timestamp = '2026-12-01T10:15:00'; server = 'slecht'; message = 'kapot <script>' })
            })
        }
        $html | Should -BeLike '*Rapport pc&lt;1&gt; - 2026-12-01*'
        $html | Should -BeLike '*<tr><td>goed</td><td>100%</td>*'
        $html | Should -BeLike '*<tr class="bad"><td>slecht</td><td>50.5%</td><td>3</td><td>3</td><td>ja</td>*'
        $html | Should -BeLike '*<td>nooit</td><td>-</td>*'
        $html | Should -BeLike '*10:15:00</span> slecht: kapot &lt;script&gt;*'
    }

    It 'says so when there was no activity and no errors' {
        $html = InModuleScope GameServerManager { ConvertTo-GsmReportHtml -Data ([pscustomobject]@{ Host = 'pc'; Date = [datetime]'2026-12-01'; Servers = @(); Errors = @() }) }
        $html | Should -BeLike '*Geen servers met activiteit op deze dag.*'
        $html | Should -BeLike '*<p>Geen fouten.</p>*'
    }
}
