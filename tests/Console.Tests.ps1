BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    InModuleScope GameServerManager {
        Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; DesiredState = 'Running' })
        Save-GsmServerRecord -Record ([ordered]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Container = 'gsm-ut'; DesiredState = 'Running' })
    }
    $script:sent = [System.Collections.Generic.List[object]]::new()
    Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
        $script:sent.Add([pscustomobject]@{ Container = $ArgumentList[0]; Prefix = $ArgumentList[1]; Command = $ArgumentList[2]; Wait = $ArgumentList[3] })
        'ok'
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Server records' {
    It 'fills in defaults for fields that older server files do not have' {
        $rec = InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }
        $rec.RecoveryFailed | Should -BeFalse
        @($rec.RestartAttempts).Count | Should -Be 0
        $rec.Backup.Retention | Should -Be 7
    }
}

Describe 'Send-GameServerCommand' {
    BeforeEach { $script:sent.Clear() }

    It 'runs the command through rcon-cli for Minecraft' {
        Send-GameServerCommand -Name 'mc' -Command 'say hallo' | Should -Be 'ok'
        $sent[0].Container | Should -Be 'gsm-mc'
        $sent[0].Prefix | Should -Be @('rcon-cli')
        $sent[0].Command | Should -Be 'say hallo'
    }

    It 'writes the command to the audit trail' {
        Set-GsmAuditUser -UserName 'vriend2'
        Send-GameServerCommand -Name 'mc' -Command 'kick bob' | Out-Null
        (Get-GsmLog -Server 'mc' | Where-Object action -eq 'SendCommand' | Select-Object -First 1).user | Should -Be 'vriend2'
        Set-GsmAuditUser -UserName ''
    }

    It 'writes the command to the console file for Unturned and waits for the answer' {
        Send-GameServerCommand -Name 'ut' -Command 'save' | Out-Null
        $sent[-1].Prefix | Should -Be @('sh', '-c', 'set -f; echo $0 >> /tmp/console.in')
        $sent[-1].Command | Should -Be 'save'
    }

    It 'treats a stop command typed in the console as a stop, not a crash' {
        Send-GameServerCommand -Name 'mc' -Command 'stop' | Out-Null
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).DesiredState | Should -Be 'Stopped'
        $null = InModuleScope GameServerManager { Update-GsmServerRecord -Name 'mc' -Change { param($x) $x.DesiredState = 'Running' } }
    }

    It 'does not treat other commands that contain the word as a stop' {
        Send-GameServerCommand -Name 'mc' -Command 'say we stop at 10' | Out-Null
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).DesiredState | Should -Be 'Running'
    }

    It 'refuses games without console support' {
        @'
@{ Id = 'noconsole'; DisplayName = 'X'; Image = 'x/y:1'; DataPath = '/d'; ReadyPattern = 'r'
   Ports = @(@{ Name = 'game'; ContainerPort = 1; Protocol = 'tcp'; DefaultHostPort = 1 })
   MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 } }
'@ | Set-Content (Join-Path $env:GSM_HOME 'profiles' 'noconsole.psd1')
        InModuleScope GameServerManager { Save-GsmServerRecord -Record ([ordered]@{ Name = 'nc'; Game = 'noconsole'; Host = 'local'; Container = 'gsm-nc'; DesiredState = 'Running' }) }
        { Send-GameServerCommand -Name 'nc' -Command 'save' } | Should -Throw '*ondersteunt (nog) geen console*'
    }
}

Describe 'Save-GameServer' {
    It 'sends the profile save command and records the time' {
        $script:sent.Clear()
        Save-GameServer -Name 'mc'
        $sent[0].Command | Should -Be 'save-all flush'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).LastSaveAt | Should -Not -BeNullOrEmpty
    }
}
