# Integration test against a REAL Windows host over WinRM (see docs/windows-host-testen.md).
# There is no way to simulate this one, so it only runs when you name a host:
#   $env:GSM_TEST_WINRM_HOST = 'GSM-WIN'      # computer name of the Windows (virtual) machine
#   Invoke-Pester ./tests/Integration/WindowsHost.Integration.Tests.ps1 -Output Detailed
# Run it from a Windows control node: PowerShell on Linux/macOS has no WinRM client.
# It only touches containers and volumes with its own random names on that host.
BeforeDiscovery {
    $script:noHost = -not $env:GSM_TEST_WINRM_HOST
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:address = $env:GSM_TEST_WINRM_HOST

    # Runs a script block on the host through the module's own remoting layer.
    function Invoke-OnTestHost { param([scriptblock]$ScriptBlock, [object[]]$ArgumentList = @())
        & (Get-Module GameServerManager) {
            param($Sb, $Values)
            Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name 'win1') -ScriptBlock $Sb -ArgumentList $Values
        } $ScriptBlock $ArgumentList
    }
    function Wait-Healthy { param([string]$Name, [int]$Seconds)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        do { if ((Test-GameServerHealth -Name $Name).Healthy) { return $true }; Start-Sleep 3 } while ($sw.Elapsed.TotalSeconds -lt $Seconds)
        $false
    }
    if ($address) { Add-GsmHost -Name 'win1' -Address $address -Transport WinRM | Out-Null }
}

AfterAll { Clear-GsmTestEnvironment }

Describe 'Real Windows host over WinRM' -Tag 'Integration' -Skip:$noHost {
    Context 'Connection and host information' {
        It 'reaches the host and its Docker' {
            $r = Test-GsmHost -Name 'win1'
            $r.Error | Should -BeNullOrEmpty
            $r.Online | Should -BeTrue
            $r.DockerVersion | Should -Match '^\d+\.'
        }
        It 'really runs on Windows, in Windows PowerShell 5.1' {
            $v = Invoke-OnTestHost { [pscustomobject]@{ Edition = $PSVersionTable.PSEdition; Version = "$($PSVersionTable.PSVersion)"; Os = [Environment]::OSVersion.VersionString } }
            Write-Host "    $($v.Os), PowerShell $($v.Version) ($($v.Edition))"
            $v.Os | Should -BeLike '*Windows*'
            $v.Edition | Should -Be 'Desktop'
            $v.Version | Should -BeLike '5.1*'
        }
        It 'reads free memory, CPU and disk (Get-CimInstance path)' {
            $r = Get-GsmHostResource -Name 'win1'
            $r.FreeMemoryGB | Should -BeGreaterThan 0
            $r.CpuCores | Should -BeGreaterThan 0
            $r.FreeDiskGB | Should -BeGreaterThan 0
        }
        It 'sees which ports are in use (Get-NetTCPConnection path): WinRM itself listens on 5985 or 5986' {
            $used = & (Get-Module GameServerManager) { Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name 'win1') -ScriptBlock $script:HostScript.UsedPorts }
            @($used | Where-Object { $_ -in 'tcp/5985', 'tcp/5986' }) | Should -Not -BeNullOrEmpty
        }
    }

    # A tiny "game" (alpine, a few MB), so these tests are about the host, not about the game.
    Context 'Life of a server' {
        BeforeAll {
            $script:name = 'it-win-' + (Get-Random -Maximum 99999)
            @"
@{ Id = 'wintest'; DisplayName = 'Windows test'; Image = 'alpine:3.20'; DataPath = '/data'; ReadyPattern = 'READY'
   Entrypoint = 'sh'; Command = @('-c', 'trap ''exit 0'' TERM; echo READY; while true; do sleep 1; done')
   Ports = @(@{ Name = 'game'; ContainerPort = 7777; Protocol = 'tcp'; DefaultHostPort = 28977 })
   MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 }; StartupTimeoutSeconds = 20 }
"@ | Set-Content (Join-Path (Initialize-GsmConfig) 'profiles' 'wintest.psd1')
        }
        AfterAll {
            if (Get-GameServer | Where-Object Name -eq $name) { Remove-GameServer -Name $name -RemoveBackups -Confirm:$false }
        }
        It 'installs and starts a server on the host' {
            (New-GameServer -Name $name -Game 'wintest' -HostName 'win1').Status | Should -Be 'Running'
            Wait-Healthy -Name $name -Seconds 60 | Should -BeTrue
        }
        It 'backs up the world and puts it back' {
            Invoke-OnTestHost { param($c) & docker exec $c sh -c 'echo mijn-wereld > /data/world.txt' } @("gsm-$name")
            $b = Backup-GameServer -Name $name -Confirm:$false
            Invoke-OnTestHost { param($c) & docker exec $c rm /data/world.txt } @("gsm-$name")
            Restore-GameServer -Name $name -Backup $b.Name -Confirm:$false | Out-Null
            Invoke-OnTestHost { param($c) & docker exec $c cat /data/world.txt } @("gsm-$name") | Should -Be 'mijn-wereld'
        }
        It 'notices a crash and restarts the server' {
            Invoke-OnTestHost { param($c) & docker kill $c } @("gsm-$name") | Out-Null
            (Get-GameServer -Name $name).Status | Should -Be 'Crashed'
            (Invoke-GameServerMonitor -WarningAction SilentlyContinue | Where-Object Name -eq $name).Action | Should -Be 'Restart'
            (Get-GameServer -Name $name).Status | Should -Be 'Recovered'
        }
        It 'stops and removes it, with its volume' {
            Wait-Healthy -Name $name -Seconds 60 | Should -BeTrue
            Stop-GameServer -Name $name
            (Get-GameServer -Name $name).Status | Should -Be 'Stopped'
            Remove-GameServer -Name $name -RemoveBackups -Confirm:$false
            Invoke-OnTestHost { & docker ps -a --format '{{.Names}}' } | Should -Not -Contain "gsm-$name"
            Invoke-OnTestHost { & docker volume ls -q } | Should -Not -Contain "gsm-$name-data"
        }
    }

    Context 'A real game' {
        BeforeAll { $script:mc = 'it-wmc-' + (Get-Random -Maximum 99999) }
        AfterAll {
            if (Get-GameServer | Where-Object Name -eq $mc) { Remove-GameServer -Name $mc -RemoveBackups -Confirm:$false }
        }
        It 'installs Minecraft, which becomes ready and answers console commands' {
            New-GameServer -Name $mc -Game 'minecraft-java' -HostName 'win1' | Out-Null
            Wait-Healthy -Name $mc -Seconds 420 | Should -BeTrue
            Send-GameServerCommand -Name $mc -Command 'list' | Should -BeLike '*players online*'
        }
    }
}
