# Moving a server to another host, with the hosts' Docker mocked.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    Add-GsmHost -Name 'pc2' -Address '10.0.0.7' -Transport SSH -User 'kz' | Out-Null
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    function Save-TestServer {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; ContainerId = 'old'; Volume = 'gsm-mc-data'
                DesiredState = 'Running'; MemoryGB = 3; Password = $null; Image = 'itzg/minecraft-server:latest'; ReadyForStart = 'x'; RestartAttempts = @(); RecoveryFailed = $false
                Ports = @(@{ Name = 'game'; HostPort = 25570; ContainerPort = 25565; Protocol = 'tcp' })
                Backup = [ordered]@{ IntervalMinutes = 60; Retention = 7; CopyToHost = 'pc2' } })
        }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Move-GameServer' {
    BeforeEach {
        Save-TestServer
        $script:fake = @{ Free = 16; VolumeThere = $false; Used = @(); Healthy = $true; Calls = [System.Collections.Generic.List[string]]::new(); Spec = $null }
        $script:actions = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            $script:fake.Calls.Add("$kind@$($GsmHost.Name)")
            switch ($kind) {
                'Resources' { [pscustomobject]@{ FreeMemoryGB = $script:fake.Free; CpuCores = 4; FreeDiskGB = 100 } }
                'VolumeExists' { $script:fake.VolumeThere }
                'UsedPorts' { $script:fake.Used }
                'CreateContainer' { $script:fake.Spec = $ArgumentList[0]; 'newid' }
            }
        }
        Mock Get-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'mc'; Status = 'Running' } }
        Mock Invoke-GsmServerAction -ModuleName GameServerManager -MockWith { $script:actions.Add("$Action@$((InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).Host)") }
        Mock Backup-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'mc-20261209-100000-pre-move.tar.gz' } }
        Mock Copy-GsmBackupFile -ModuleName GameServerManager -MockWith { }
        Mock Wait-GsmServerHealthy -ModuleName GameServerManager -MockWith { $script:fake.Healthy }
    }
    It 'moves the world, starts it on the new host and only then removes the old one' {
        Move-GameServer -Name 'mc' -DestinationHost 'pc2' -Confirm:$false | Out-Null
        Should -Invoke Copy-GsmBackupFile -ModuleName GameServerManager -ParameterFilter { $FromHost -eq 'local' -and $ToHost -eq 'pc2' -and $FileName -like '*pre-move*' }
        $fake.Calls | Should -Contain 'BackupRestore@pc2'
        $fake.Calls[-1] | Should -Be 'RemoveContainer@local'
        $actions | Should -Be @('Stop@local', 'Start@pc2')
        $rec = InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }
        $rec.Host | Should -Be 'pc2'
        $rec.ContainerId | Should -Be 'newid'
        $rec.Ports[0].HostPort | Should -Be 25570       # the same port, it is free there
        $rec.Backup.CopyToHost | Should -Be 'local'     # the old host now keeps the copies
        $fake.Spec.Image | Should -Be 'itzg/minecraft-server:latest'
        (Get-GsmLog -Server 'mc' | Where-Object { $_.action -eq 'Move' } | Select-Object -First 1).result | Should -Be 'Success'
    }
    It 'takes the next free port when the old one is taken there' {
        $fake.Used = @('tcp/25570')
        Move-GameServer -Name 'mc' -DestinationHost 'pc2' -Confirm:$false | Out-Null
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).Ports[0].HostPort | Should -Not -Be 25570
    }
    It 'checks the destination before changing anything' {
        $fake.Free = 1
        { Move-GameServer -Name 'mc' -DestinationHost 'pc2' -Confirm:$false -WarningAction SilentlyContinue } | Should -Throw '*RAM*'
        $fake.Free = 16; $fake.VolumeThere = $true
        { Move-GameServer -Name 'mc' -DestinationHost 'pc2' -Confirm:$false -WarningAction SilentlyContinue } | Should -Throw '*niet overschreven*'
        { Move-GameServer -Name 'mc' -DestinationHost 'local' -Confirm:$false } | Should -Throw '*staat al op*'
        $actions | Should -BeNullOrEmpty
        Should -Invoke Backup-GameServer -ModuleName GameServerManager -Times 0
    }
    It 'cleans up the new host and keeps the server on the old one when it does not start there' {
        $fake.Healthy = $false
        { Move-GameServer -Name 'mc' -DestinationHost 'pc2' -Confirm:$false } | Should -Throw '*staat nog op ''local''*'
        $fake.Calls | Should -Contain 'RemoveContainer@pc2'
        $fake.Calls | Should -Not -Contain 'RemoveContainer@local'
        $rec = InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }
        $rec.Host | Should -Be 'local'
        $rec.ContainerId | Should -Be 'old'
        $actions[-1] | Should -Be 'Start@local'
        (Get-GsmLog -Server 'mc' | Where-Object { $_.action -eq 'Move' } | Select-Object -First 1).level | Should -Be 'ERROR'
    }
    It 'changes nothing when the back-up beforehand fails' {
        Mock Backup-GameServer -ModuleName GameServerManager -MockWith { throw 'schijf vol' }
        { Move-GameServer -Name 'mc' -DestinationHost 'pc2' -Confirm:$false } | Should -Throw '*niets veranderd*'
        $actions | Should -Be @('Stop@local', 'Start@local')
    }
    It 'stops a stopped server again after the check on the new host' {
        Mock Get-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'mc'; Status = 'Stopped' } }
        Move-GameServer -Name 'mc' -DestinationHost 'pc2' -Confirm:$false | Out-Null
        $actions | Should -Be @('Start@pc2', 'Stop@pc2')
    }
}

Describe 'Get-GsmUsedPort' {
    It 'counts bound ports and the ports of our servers on that host' {
        Save-TestServer
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { 'udp/27015' }
        $used = InModuleScope GameServerManager { Get-GsmUsedPort -GsmHost (Get-GsmHost -Name 'local') }
        $used | Should -Be @('udp/27015', 'tcp/25570')
    }
}
