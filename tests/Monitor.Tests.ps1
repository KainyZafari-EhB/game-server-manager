BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    $script:now = [datetime]'2026-11-16 12:00:00'

    function Get-Decision {
        param($Record, $State, [bool]$Reachable = $true)
        InModuleScope GameServerManager -Parameters @{ R = $Record; S = $State; H = $Reachable; N = $script:now } {
            Get-GsmMonitorDecision -Record $R -State $S -HostReachable $H -Now $N -MaxAttempts 3 -WindowMinutes 30 -StartupTimeoutSeconds 300
        }
    }
    function New-Rec { param($Desired = 'Running', $Attempts = @(), $Failed = $false)
        [pscustomobject]@{ DesiredState = $Desired; RestartAttempts = $Attempts; RecoveryFailed = $Failed } }
    function New-State { param($Running = $true, $Ready = $true, $Uptime = 10)
        [pscustomobject]@{ Exists = $true; Running = $Running; Ready = $Ready; ExitCode = 137; UptimeSeconds = $Uptime; StartedAt = 's1' } }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Get-GsmMonitorDecision' {
    It 'does nothing for a server the user stopped' {
        (Get-Decision (New-Rec -Desired 'Stopped') (New-State -Running $false)).Status | Should -Be 'Stopped'
    }
    It 'reports Unknown when the host is unreachable' {
        (Get-Decision (New-Rec) $null -Reachable $false).Status | Should -Be 'Unknown'
    }
    It 'reports Missing when the container is gone' {
        $d = Get-Decision (New-Rec) $null
        $d.Status | Should -Be 'Missing'; $d.Action | Should -Be 'None'
    }
    It 'is Healthy when running and ready' {
        (Get-Decision (New-Rec) (New-State)).Status | Should -Be 'Healthy'
    }
    It 'is Starting while within the startup timeout' {
        (Get-Decision (New-Rec) (New-State -Ready $false -Uptime 60)).Status | Should -Be 'Starting'
    }
    It 'is NotReady after the startup timeout, without restarting' {
        $d = Get-Decision (New-Rec) (New-State -Ready $false -Uptime 600)
        $d.Status | Should -Be 'NotReady'; $d.Action | Should -Be 'None'
    }
    It 'restarts a crashed server and records the attempt' {
        $d = Get-Decision (New-Rec) (New-State -Running $false)
        $d.Action | Should -Be 'Restart'
        $d.Attempts | Should -HaveCount 1
        $d.Message | Should -BeLike '*poging 1/3*'
    }
    It 'gives up after the maximum attempts within the window' {
        $recent = @($now.AddMinutes(-5), $now.AddMinutes(-3), $now.AddMinutes(-1))
        (Get-Decision (New-Rec -Attempts $recent) (New-State -Running $false)).Action | Should -Be 'GiveUp'
    }
    It 'forgets attempts older than the window' {
        $old = @($now.AddHours(-2), $now.AddHours(-1.5), $now.AddMinutes(-45))
        $d = Get-Decision (New-Rec -Attempts $old) (New-State -Running $false)
        $d.Action | Should -Be 'Restart'
        $d.Attempts | Should -HaveCount 1
    }
    It 'stays quiet after giving up until the user acts' {
        $d = Get-Decision (New-Rec -Failed $true) (New-State -Running $false)
        $d.Status | Should -Be 'GaveUp'; $d.Action | Should -Be 'None'
    }
}

Describe 'Invoke-GameServerMonitor' {
    BeforeEach {
        InModuleScope GameServerManager {
            Get-ChildItem (Get-GsmPath -Name Servers) -Filter *.json | Remove-Item
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; Ports = @(); DesiredState = 'Running' })
        }
        $script:started = [System.Collections.Generic.List[string]]::new()
        $script:running = $false
        Mock Get-GameServerCatalog -ModuleName GameServerManager -MockWith { }
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            foreach ($h in $GsmHost) {
                $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
                $out = $null
                if ($kind -eq 'MonitorState') {
                    $out = [pscustomobject]@{ Container = 'gsm-mc'; Exists = $true; Running = $script:running; Ready = $script:running; ExitCode = 1; StartedAt = 's1'; UptimeSeconds = 5 }
                }
                elseif ($kind -eq 'StartContainer') { $script:started.Add("$($h.Name)") }
                [pscustomobject]@{ Host = $h.Name; Success = $true; Output = $out; Error = $null }
            }
        }
    }

    It 'restarts a crashed server as the monitor and logs a warning' {
        $r = Invoke-GameServerMonitor -WarningAction SilentlyContinue
        $r.Action | Should -Be 'Restart'
        $script:started | Should -HaveCount 1
        $rec = InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }
        $rec.LastStartedBy | Should -Be 'monitor'
        @($rec.RestartAttempts) | Should -HaveCount 1
        (Get-GsmLog -Server 'mc' -Level WARNING | Select-Object -First 1).result | Should -Be 'Restarting'
    }

    It 'stops restarting after 3 attempts and logs one error' {
        1..5 | ForEach-Object { Invoke-GameServerMonitor -WarningAction SilentlyContinue | Out-Null }
        $script:started | Should -HaveCount 3
        @(Get-GsmLog -Server 'mc' -Level ERROR | Where-Object result -eq 'GaveUp') | Should -HaveCount 1
    }

    It 'logs recovery once the restarted server is ready, and remembers the ready start' {
        Invoke-GameServerMonitor -WarningAction SilentlyContinue | Out-Null
        $script:running = $true
        (Invoke-GameServerMonitor).Status | Should -Be 'Healthy'
        Get-GsmLog -Server 'mc' | Where-Object result -eq 'Recovered' | Should -Not -BeNullOrEmpty
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).ReadyForStart | Should -Be 's1'
    }

    It 'checks for a newer version once a started server is ready, not every round' {
        $file = InModuleScope GameServerManager { Get-GsmPath -Name Settings }
        $saved = Get-Content $file -Raw
        try {
            $s = $saved | ConvertFrom-Json -AsHashtable; $s.UpdateCheck = @{ OnStart = $true }; $s | ConvertTo-Json -Depth 6 | Set-Content $file
            Mock Test-GameServerUpdate -ModuleName GameServerManager -MockWith { }
            $script:running = $true
            1..3 | ForEach-Object { Invoke-GameServerMonitor | Out-Null }
            Should -Invoke Test-GameServerUpdate -ModuleName GameServerManager -Times 1 -Exactly -ParameterFilter { $Name -eq 'mc' }
        }
        finally { $saved | Set-Content $file }
    }
    It 'makes the Minecraft item list once a started server is ready, so the page does not wait for it' {
        $script:running = $true
        1..2 | ForEach-Object { Invoke-GameServerMonitor | Out-Null }
        Should -Invoke Get-GameServerCatalog -ModuleName GameServerManager -Times 1 -Exactly -ParameterFilter { $Name -eq 'mc' -and $Catalog -eq 'item' }
    }
    It 'does not check when UpdateCheck.OnStart is off' {
        Mock Test-GameServerUpdate -ModuleName GameServerManager -MockWith { }
        $script:running = $true
        Invoke-GameServerMonitor | Out-Null
        Should -Invoke Test-GameServerUpdate -ModuleName GameServerManager -Times 0
    }
}

Describe 'Test-GsmTaskDue' {
    It 'is disabled with interval 0' {
        InModuleScope GameServerManager { Test-GsmTaskDue -Last $null -Since $null -IntervalMinutes 0 } | Should -BeFalse
    }
    It 'counts from creation when the task never ran' {
        InModuleScope GameServerManager -Parameters @{ N = $now } {
            Test-GsmTaskDue -Last $null -Since $N.AddMinutes(-10) -IntervalMinutes 15 -Now $N
            Test-GsmTaskDue -Last $null -Since $N.AddMinutes(-20) -IntervalMinutes 15 -Now $N
        } | Should -Be @($false, $true)
    }
    It 'is due once the interval passed since the last run' {
        InModuleScope GameServerManager -Parameters @{ N = $now } {
            Test-GsmTaskDue -Last $N.AddMinutes(-14).ToString('o') -IntervalMinutes 15 -Now $N
            Test-GsmTaskDue -Last $N.AddMinutes(-15).ToString('o') -IntervalMinutes 15 -Now $N
        } | Should -Be @($false, $true)
    }
}

Describe 'Invoke-GsmScheduledTask' {
    BeforeEach {
        InModuleScope GameServerManager -Parameters @{ N = $now } {
            Get-ChildItem (Get-GsmPath -Name Servers) -Filter *.json | Remove-Item
            $base = @{ Game = 'minecraft-java'; Host = 'local'; Ports = @(); DesiredState = 'Running'; CreatedAt = $N.AddDays(-1).ToString('o') }
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'due' } + $base + @{ LastMonitorStatus = 'Healthy'; AutosaveMinutes = 15; LastSaveAt = $N.AddMinutes(-20).ToString('o')
                Backup = @{ IntervalMinutes = 60; Retention = 3 }; LastBackup = @{ At = $N.AddMinutes(-30).ToString('o') } })
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'down' } + $base + @{ LastMonitorStatus = 'GaveUp'; AutosaveMinutes = 15; Backup = @{ IntervalMinutes = 60; Retention = 3 } })
        }
        Mock Invoke-GameServerMonitor -ModuleName GameServerManager -MockWith { }
        Mock Save-GameServer -ModuleName GameServerManager -MockWith { }
        Mock Backup-GameServer -ModuleName GameServerManager -MockWith { }
    }

    It 'autosaves only healthy servers whose interval passed' {
        $r = Invoke-GsmScheduledTask -Now $now
        Should -Invoke Save-GameServer -ModuleName GameServerManager -Times 1 -Exactly -ParameterFilter { $Name -eq 'due' }
        Should -Invoke Backup-GameServer -ModuleName GameServerManager -Times 0 -Exactly
        $r.Saved | Should -Be 1
    }

    It 'makes a scheduled backup when the interval passed' {
        Invoke-GsmScheduledTask -Now $now.AddMinutes(31) | Out-Null
        Should -Invoke Backup-GameServer -ModuleName GameServerManager -Times 1 -Exactly -ParameterFilter { $Name -eq 'due' -and $Label -eq 'scheduled' }
    }

    It 'keeps going and counts errors when a task fails' {
        Mock Save-GameServer -ModuleName GameServerManager -MockWith { throw 'rcon down' }
        (Invoke-GsmScheduledTask -Now $now).Errors | Should -Be 1
        (Get-GsmLog -Server 'due' -Level ERROR | Select-Object -First 1).action | Should -Be 'Autosave'
    }

    It "makes yesterday's report once per day, also after a restart of the scheduler" {
        Mock New-GsmReport -ModuleName GameServerManager -MockWith { }
        InModuleScope GameServerManager {
            $script:LastReportDay = [datetime]::MinValue
            Remove-Item (Get-GsmPath -Name Reports) -Recurse -Force -ErrorAction SilentlyContinue
        }
        Invoke-GsmScheduledTask -Now $now | Out-Null
        Should -Invoke New-GsmReport -ModuleName GameServerManager -Times 1 -Exactly -ParameterFilter { $Date -eq $now.Date.AddDays(-1) }

        # Same day again: nothing new
        Invoke-GsmScheduledTask -Now $now.AddHours(1) | Out-Null
        Should -Invoke New-GsmReport -ModuleName GameServerManager -Times 1 -Exactly

        # Scheduler restarted (memory lost) but the report file exists: not made again
        Mock Get-GsmReport -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Host = 'local'; Date = $now.Date.AddDays(-1) } }
        InModuleScope GameServerManager { $script:LastReportDay = [datetime]::MinValue }
        Invoke-GsmScheduledTask -Now $now.AddHours(2) | Out-Null
        Should -Invoke New-GsmReport -ModuleName GameServerManager -Times 1 -Exactly
    }
}

Describe 'Health host script' {
    BeforeAll {
        # A fake docker: a start time with 7 decimals, which ConvertFrom-Json turns into a [datetime].
        $global:FakeDockerArgs = [System.Collections.Generic.List[string]]::new()
        function global:docker {
            $global:FakeDockerArgs.Add(($args -join ' '))
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'inspect' -and $args[1] -eq '-f') { return '2026-12-09T17:56:01.0857989Z' }
            if ($args[0] -eq 'inspect') { return '[{"State":{"Running":true,"ExitCode":0,"StartedAt":"2026-12-09T17:56:01.0857989Z"}}]' }
            if ($args[0] -eq 'logs') {
                if ($args[2] -ne '2026-12-09T17:56:01.0857989Z') { $global:LASTEXITCODE = 1; return "invalid value for since: $($args[2])" }
                return 'Loading level: 100%'
            }
        }
    }
    AfterAll { Remove-Item function:global:docker -ErrorAction SilentlyContinue; Remove-Variable FakeDockerArgs -Scope Global -ErrorAction SilentlyContinue }

    It 'finds the ready line also when the start time has 7 decimals' {
        $h = & $script:HS.Health 'gsm-ut' 'Loading level: 100%'
        $h.Ready | Should -BeTrue
        $global:FakeDockerArgs | Should -Contain 'logs --since 2026-12-09T17:56:01.0857989Z gsm-ut'
    }
}
