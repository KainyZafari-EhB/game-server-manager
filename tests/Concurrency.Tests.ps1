# Several runspaces (web requests, the scheduler timer, a PowerShell prompt) change server records
# at the same time. These tests simulate a user action happening in the middle of a monitor round.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }

    function New-TestRecord {
        param([string]$Name = 'mc', [string]$Desired = 'Running')
        InModuleScope GameServerManager -Parameters @{ N = $Name; D = $Desired } {
            Get-ChildItem (Get-GsmPath -Name Servers) -Filter *.json | Remove-Item
            Save-GsmServerRecord -Record ([ordered]@{ Name = $N; Game = 'minecraft-java'; Host = 'local'; Container = "gsm-$N"; Ports = @(); DesiredState = $D })
        }
    }
    function Get-TestRecord { param([string]$Name = 'mc') InModuleScope GameServerManager -Parameters @{ N = $Name } { Get-GsmServerRecord -Name $N } }

    # Docker says: container exists but is not running. $script:DuringQuery runs while the
    # monitor waits for the hosts, i.e. in the middle of the round.
    function Set-StoppedContainerHost {
        param([scriptblock]$DuringQuery = {})
        $script:DuringQuery = $DuringQuery
        $script:started = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            foreach ($h in $GsmHost) {
                $out = $null
                if ($ScriptBlock.ToString() -eq $script:HS.MonitorState.ToString()) {
                    & $script:DuringQuery
                    $out = [pscustomobject]@{ Container = 'gsm-mc'; Exists = $true; Running = $false; Ready = $false; ExitCode = 0; StartedAt = 's1'; UptimeSeconds = $null }
                }
                elseif ($ScriptBlock.ToString() -eq $script:HS.StartContainer.ToString()) { $script:started.Add($h.Name) }
                [pscustomobject]@{ Host = $h.Name; Success = $true; Output = $out; Error = $null }
            }
        }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Enter-GsmLock' {
    It 'gives the lock to one holder at a time and times out with an explanation' {
        InModuleScope GameServerManager {
            $first = Enter-GsmLock -Name 'test-lock'
            try {
                { Enter-GsmLock -Name 'test-lock' -TimeoutSeconds 0 } | Should -Throw "*vergrendeling 'test-lock'*"
            }
            finally { $first.Dispose() }
            $again = Enter-GsmLock -Name 'test-lock' -TimeoutSeconds 0
            $again.Dispose()
        }
    }
    It 'refuses lock names that could escape the locks folder' {
        InModuleScope GameServerManager { { Enter-GsmLock -Name '../x' } | Should -Throw }
    }
}

Describe 'Update-GsmServerRecord' {
    It 'changes only the given fields and keeps the rest from disk' {
        New-TestRecord
        InModuleScope GameServerManager { Update-GsmServerRecord -Name 'mc' -Property @{ LastSaveAt = 'x' } | Out-Null }
        $rec = Get-TestRecord
        $rec.LastSaveAt | Should -Be 'x'
        $rec.DesiredState | Should -Be 'Running'
    }
    It 'does not recreate a removed record' {
        InModuleScope GameServerManager {
            Get-ChildItem (Get-GsmPath -Name Servers) -Filter *.json | Remove-Item
            Update-GsmServerRecord -Name 'mc' -Property @{ LastSaveAt = 'x' } | Should -BeNullOrEmpty
            Get-GsmServerRecord -Name 'mc' | Should -BeNullOrEmpty
        }
    }
}

Describe 'Monitor round racing with user actions' {
    It 'does not restart a server the user stopped during the round, and keeps it Stopped' {
        New-TestRecord
        Set-StoppedContainerHost -DuringQuery {
            InModuleScope GameServerManager { Update-GsmServerRecord -Name 'mc' -Property @{ DesiredState = 'Stopped'; DesiredStateChangedAt = (Get-Date).ToString('o') } | Out-Null }
        }
        Invoke-GameServerMonitor -WarningAction SilentlyContinue | Out-Null
        $script:started | Should -HaveCount 0
        (Get-TestRecord).DesiredState | Should -Be 'Stopped'

        # Next round: the stop is simply seen as Stopped, still no restart.
        Set-StoppedContainerHost
        (Invoke-GameServerMonitor).Status | Should -Be 'Stopped'
        $script:started | Should -HaveCount 0
    }

    It 'does not bring back a server that was removed during the round' {
        New-TestRecord
        Set-StoppedContainerHost -DuringQuery {
            InModuleScope GameServerManager { Remove-GsmServerRecord -Name 'mc' }
        }
        Invoke-GameServerMonitor -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        Get-TestRecord | Should -BeNullOrEmpty
        $script:started | Should -HaveCount 0
    }

    It 'still restarts a real crash' {
        New-TestRecord
        Set-StoppedContainerHost
        (Invoke-GameServerMonitor -WarningAction SilentlyContinue).Action | Should -Be 'Restart'
        $script:started | Should -HaveCount 1
    }

    It 'does not restart when the user stops the server between the decision and the restart' {
        New-TestRecord
        Set-StoppedContainerHost
        Mock Write-GsmStatusSample -ModuleName GameServerManager -MockWith {
            # Runs after the decision was saved, before the restart.
            InModuleScope GameServerManager { Update-GsmServerRecord -Name 'mc' -Property @{ DesiredState = 'Stopped' } | Out-Null }
        }
        Invoke-GameServerMonitor -WarningAction SilentlyContinue | Out-Null
        $script:started | Should -HaveCount 0
    }
}

Describe 'Stopping records the intent first' {
    It 'sets DesiredState to Stopped before waiting for the server, so the monitor leaves it alone' {
        New-TestRecord
        $script:seen = $null
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $script:seen = (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).DesiredState
            [pscustomobject]@{ Exists = $true; Running = $true; Ready = $true; ExitCode = 0 }
        }
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Host = 'local'; Success = $true; Output = $null; Error = $null } }
        Stop-GameServer -Name 'mc'
        $script:seen | Should -Be 'Stopped'
    }

    It 'waits for several starting servers at the same time, not one after another' {
        InModuleScope GameServerManager {
            Get-ChildItem (Get-GsmPath -Name Servers) -Filter *.json | Remove-Item
            foreach ($n in 'one', 'two') { Save-GsmServerRecord -Record ([ordered]@{ Name = $n; Game = 'minecraft-java'; Host = 'local'; Container = "gsm-$n"; Ports = @(); DesiredState = 'Running' }) }
        }
        $script:sleeps = 0
        $script:polls = @{ 'gsm-one' = 0; 'gsm-two' = 0 }
        Mock Start-Sleep -ModuleName GameServerManager -MockWith { $script:sleeps++ }
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $c = $ArgumentList[0]; $script:polls[$c]++
            [pscustomobject]@{ Exists = $true; Running = $true; Ready = ($script:polls[$c] -ge 3); ExitCode = 0 }
        }
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Host = 'local'; Success = $true; Output = $null; Error = $null } }
        Stop-GameServer -Name 'one', 'two'
        # Both get ready on their 3rd poll: 2 sleeps in total (4 if waited for one after another).
        $script:sleeps | Should -Be 2
    }
}

Describe 'Set-GsmServerRecord' {
    It 'replaces an existing record, but never brings back a removed one' {
        New-TestRecord
        InModuleScope GameServerManager {
            $rec = Get-GsmServerRecord -Name 'mc'
            $rec.DesiredState = 'Stopped'
            Set-GsmServerRecord -Record $rec
            (Get-GsmServerRecord -Name 'mc').DesiredState | Should -Be 'Stopped'
            Remove-GsmServerRecord -Name 'mc'
            Set-GsmServerRecord -Record $rec
            Get-GsmServerRecord -Name 'mc' | Should -BeNullOrEmpty
        }
    }
}

Describe 'Server records and names' {
    It 'never reads or writes a file for an invalid name (no path tricks)' {
        InModuleScope GameServerManager {
            Get-GsmServerRecord -Name '../settings' | Should -BeNullOrEmpty
            { Save-GsmServerRecord -Record @{ Name = '../x' } } | Should -Throw '*Ongeldige servernaam*'
            { Remove-GsmServerRecord -Name '..\x' } | Should -Throw '*Ongeldige servernaam*'
        }
    }
    It 'drops a plain-text password from an older server file and keeps only PasswordSet' {
        InModuleScope GameServerManager {
            $file = Join-Path (Get-GsmPath -Name Servers) 'old.json'
            @{ Name = 'old'; Game = 'unturned'; Host = 'local'; Container = 'gsm-old'; Ports = @(); DesiredState = 'Stopped'; Password = 'geheim123' } | ConvertTo-Json | Set-Content $file
            $rec = Get-GsmServerRecord -Name 'old'
            $rec.PasswordSet | Should -BeTrue
            Update-GsmServerRecord -Name 'old' -Property @{ LastSaveAt = 'x' } | Out-Null
            Get-Content $file -Raw | Should -Not -Match 'geheim123'
            (Get-GsmServerRecord -Name 'old').PasswordSet | Should -BeTrue
        }
    }
}

Describe 'Get-GsmServerPassword' {
    It 'reads the password of a PasswordEnv game from the container, and nothing for other games' {
        InModuleScope GameServerManager {
            Mock Invoke-GsmOnSingleHost { if ($ArgumentList[1] -eq 'SERVER_PASSWORD') { 'uitcontainer' } }
            $rec = [pscustomobject]@{ Name = 'x'; Host = 'local'; Container = 'gsm-x' }
            Get-GsmServerPassword -Record $rec -GameProfile ([pscustomobject]@{ PasswordEnv = 'SERVER_PASSWORD' }) | Should -Be 'uitcontainer'
            Get-GsmServerPassword -Record $rec -GameProfile ([pscustomobject]@{ PasswordEnv = $null }) | Should -BeNullOrEmpty
            # A server file from an older version still has it: that one wins.
            $old = [pscustomobject]@{ Name = 'x'; Host = 'local'; Container = 'gsm-x'; Password = 'oud' }
            Get-GsmServerPassword -Record $old -GameProfile ([pscustomobject]@{ PasswordEnv = 'SERVER_PASSWORD' }) | Should -Be 'oud'
        }
    }
}

Describe 'Get-GsmServerHealth' {
    It 'asks the server''s host with the game''s ready pattern' {
        InModuleScope GameServerManager {
            Mock Invoke-GsmOnSingleHost { [pscustomobject]@{ Running = $true; Ready = ($ArgumentList[1] -eq 'Done') } }
            (Get-GsmServerHealth -Record ([pscustomobject]@{ Host = 'local'; Container = 'gsm-x' }) -GameProfile ([pscustomobject]@{ ReadyPattern = 'Done' })).Ready | Should -BeTrue
        }
    }
}

Describe 'Monitor restart of an unresponsive server' {
    It 'keeps the desired state Running when the monitor stops a server to restart it' {
        New-TestRecord
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Exists = $true; Running = $false; Ready = $false; ExitCode = 0 } }
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Host = 'local'; Success = $true; Output = $null; Error = $null } }
        InModuleScope GameServerManager { Invoke-GsmServerAction -Name 'mc' -Action Stop -StartedBy 'monitor' }
        (Get-TestRecord).DesiredState | Should -Be 'Running'
    }
}
