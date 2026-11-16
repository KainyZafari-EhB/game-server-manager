BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    Add-GsmHost -Name 'remote1' -Address '10.0.0.5' -Transport SSH -User 'kz' | Out-Null
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Test-GsmHost' {
    It 'reports each host as online or offline with the reason' {
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            [pscustomobject]@{ Host = 'local'; Success = $true; Output = '29.0.0'; Error = $null }
            [pscustomobject]@{ Host = 'remote1'; Success = $false; Output = $null; Error = 'Connection refused' }
        }
        $r = Test-GsmHost
        ($r | Where-Object Host -eq 'local').DockerVersion | Should -Be '29.0.0'
        ($r | Where-Object Host -eq 'remote1').Online | Should -BeFalse
        ($r | Where-Object Host -eq 'remote1').Error | Should -Be 'Connection refused'
    }
    It 'asks only the requested host' {
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Host = $GsmHost[0].Name; Success = $true; Output = '1'; Error = $null } }
        Test-GsmHost -Name 'remote1' | Out-Null
        Should -Invoke Invoke-GsmOnHost -ModuleName GameServerManager -ParameterFilter { @($GsmHost).Count -eq 1 -and $GsmHost[0].Name -eq 'remote1' }
    }
}

Describe 'Get-GsmHostResource' {
    It 'returns resources of reachable hosts and logs a warning for the others' {
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            [pscustomobject]@{ Host = 'local'; Success = $true; Output = [pscustomobject]@{ FreeMemoryGB = 8; CpuCores = 4; FreeDiskGB = 50 }; Error = $null }
            [pscustomobject]@{ Host = 'remote1'; Success = $false; Output = $null; Error = 'timeout' }
        }
        $r = @(Get-GsmHostResource -WarningAction SilentlyContinue)
        $r.Count | Should -Be 1
        $r[0].FreeMemoryGB | Should -Be 8
        (Get-GsmLog -HostName 'remote1' -Level WARNING | Select-Object -First 1).action | Should -Be 'GetResources'
    }
}

Describe 'Test-GameServerHealth' {
    BeforeAll {
        InModuleScope GameServerManager { Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; Ports = @(); DesiredState = 'Running' }) }
    }
    It 'is healthy only when running AND ready (<Running>/<Ready>)' -ForEach @(
        @{ Running = $true; Ready = $true; Healthy = $true }
        @{ Running = $true; Ready = $false; Healthy = $false }
        @{ Running = $false; Ready = $false; Healthy = $false }
    ) {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Exists = $true; Running = $Running; Ready = $Ready; ExitCode = 0 } }.GetNewClosure()
        (Test-GameServerHealth -Name 'mc').Healthy | Should -Be $Healthy
    }
    It 'passes the profile ready pattern to the host' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Exists = $true; Running = $true; Ready = $true; ExitCode = 0 } }
        Test-GameServerHealth -Name 'mc' | Out-Null
        Should -Invoke Invoke-GsmOnSingleHost -ModuleName GameServerManager -ParameterFilter { $ArgumentList[0] -eq 'gsm-mc' -and $ArgumentList[1] -like 'Done*' }
    }
    It 'throws for an unknown server' {
        { Test-GameServerHealth -Name 'nope' } | Should -Throw '*Onbekende server*'
    }
}

Describe 'Get-GameServerBackup' {
    It 'turns the host listing into backup objects' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { 'mc-20261116-100000-manual.tar.gz 1048576'; 'mc-20261116-110000-scheduled.tar.gz 2097152' }
        $b = Get-GameServerBackup -Name 'mc'
        $b.Count | Should -Be 2
        $b[0].Label | Should -Be 'scheduled'
    }
    It 'returns nothing when there are no backups' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { }
        @(Get-GameServerBackup -Name 'mc').Count | Should -Be 0
    }
}

Describe 'Start-GsmScheduler' {
    It 'runs rounds as user scheduler, logs start/stop and restores the previous user' {
        Set-GsmAuditUser -UserName 'kainy'
        $script:rounds = 0
        Mock Start-Sleep -ModuleName GameServerManager -MockWith { }
        Mock Invoke-GsmScheduledTask -ModuleName GameServerManager -MockWith {
            $script:rounds++
            $script:userDuringRound = InModuleScope GameServerManager { Get-GsmAuditUser }
            if ($script:rounds -ge 2) { throw 'stop loop' }
            [pscustomobject]@{ Time = Get-Date; Servers = 0; Restarted = 0; Saved = 0; BackedUp = 0; Errors = 0 }
        }
        { Start-GsmScheduler -IntervalSeconds 5 } | Should -Throw 'stop loop'
        $script:rounds | Should -Be 2
        $script:userDuringRound | Should -Be 'scheduler'
        InModuleScope GameServerManager { Get-GsmAuditUser } | Should -Be 'kainy'
        (Get-GsmLog | Where-Object action -eq 'Scheduler').result | Should -Contain 'Stopped'
        Set-GsmAuditUser -UserName ''
    }
}
