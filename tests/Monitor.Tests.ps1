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
}
