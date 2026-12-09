# Unit tests for the memory limit of a server (Public/Memory.ps1, the container spec and the web form).
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    Import-Module (Join-Path $PSScriptRoot '..' 'web' 'GsmWeb.psm1') -Force

    function Set-FakeMemoryHost {
        param([string]$Status = 'Stopped', [double]$TotalGB = 32)
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:Spec = $null
        $script:TotalGB = $TotalGB
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            $script:Calls.Add("$kind")
            switch ($kind) {
                'Resources' { [pscustomobject]@{ FreeMemoryGB = 10; TotalMemoryGB = $script:TotalGB; CpuCores = 8; FreeDiskGB = 100 } }
                'ImageDigests' { 'sha256:abc'; 'itzg/minecraft-server@sha256:def' }
                'CreateContainer' { $script:Spec = $ArgumentList[0]; 'newid' }
                'SetMemoryLimit' { $script:Calls.Add("limit:$($ArgumentList[0]):$($ArgumentList[1])") }
                default { }
            }
        }
        $script:Status = $Status
        Mock Get-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = $Name; Status = $script:Status } }
        Mock Stop-GameServer -ModuleName GameServerManager -MockWith { $script:Calls.Add('stop') }
        Mock Start-GameServer -ModuleName GameServerManager -MockWith { $script:Calls.Add('start') }
        Mock Wait-GsmServerHealthy -ModuleName GameServerManager -MockWith { $true }
    }
    function Save-TestServer {
        param([string]$Name, [string]$Game, [int]$MemoryGB = 2)
        InModuleScope GameServerManager -Parameters @{ N = $Name; G = $Game; M = $MemoryGB } {
            param($N, $G, $M)
            Save-GsmServerRecord -Record ([ordered]@{ Name = $N; Game = $G; Host = 'local'; Container = "gsm-$N"; Volume = "gsm-$N-data"; Ports = @(); DesiredState = 'Stopped'; MemoryGB = $M })
        }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Java heap under a memory limit' {
    It 'leaves room for Java itself and starts small' -TestCases @(
        @{ GB = 2; Max = 1536; Init = 768 }, @{ GB = 4; Max = 3072; Init = 1024 }, @{ GB = 16; Max = 14848; Init = 1024 }) {
        param($GB, $Max, $Init)
        $h = InModuleScope GameServerManager -Parameters @{ G = $GB } { param($G) Get-GsmJavaHeap -MemoryGB $G }
        $h.MaxMB | Should -Be $Max
        $h.InitMB | Should -Be $Init
        $h.LimitMB | Should -Be ($GB * 1024)
    }
    It 'gives Minecraft a growing heap and every game a hard limit' {
        InModuleScope GameServerManager {
            $mc = New-GsmContainerSpec -Name s -GameProfile (Get-GameProfile -Id minecraft-java) -MemoryGB 4
            $mc.MemoryLimitMB | Should -Be 4096
            $mc.Environment.MAX_MEMORY | Should -Be '3072M'
            $mc.Environment.INIT_MEMORY | Should -Be '1024M'
            $mc.Environment.JVM_XX_OPTS | Should -BeLike '*G1PeriodicGCInterval*'
            $mc.Environment.ContainsKey('MEMORY') | Should -BeFalse
            $ut = New-GsmContainerSpec -Name u -GameProfile (Get-GameProfile -Id unturned) -MemoryGB 3
            $ut.MemoryLimitMB | Should -Be 3072
        }
    }
    It 'passes the limit to docker create' {
        $HS.CreateContainer.ToString() | Should -BeLike "*'--memory'*'--memory-swap'*"
    }
}

Describe 'Set-GameServerMemory' {
    It 'changes the limit of Unturned at once, without a restart' {
        Set-FakeMemoryHost -Status 'Running'
        Save-TestServer -Name ut -Game unturned
        $r = Set-GameServerMemory -Name ut -MaxGB 3 -Confirm:$false
        $r.Restarted | Should -BeFalse
        $r.Message | Should -BeLike '*hooguit 3 GB*zonder herstart*'
        $script:Calls | Should -Contain 'limit:gsm-ut:3072'
        $script:Calls | Should -Not -Contain 'stop'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name ut }).MemoryGB | Should -Be 3
        (Get-GsmLog -Server ut | Where-Object action -eq 'Memory').message | Should -BeLike '*2 GB -> 3 GB*'
    }
    It 'makes the Minecraft container again with the same image, and restarts a running server only with -Restart' {
        Set-FakeMemoryHost -Status 'Running'
        Save-TestServer -Name mc -Game minecraft-java
        { Set-GameServerMemory -Name mc -MaxGB 4 -Confirm:$false } | Should -Throw '*-Restart*'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name mc }).MemoryGB | Should -Be 2
        $r = Set-GameServerMemory -Name mc -MaxGB 4 -Restart -Confirm:$false
        $r.Restarted | Should -BeTrue
        ($script:Calls -join ',') | Should -BeLike '*stop*RemoveContainer*CreateContainer*start*'
        $script:Spec.Image | Should -Be 'sha256:abc'
        $script:Spec.Pull | Should -BeFalse
        $script:Spec.Environment.MAX_MEMORY | Should -Be '3072M'
        $script:Spec.MemoryLimitMB | Should -Be 4096
    }
    It 'makes a stopped Minecraft container again without starting it' {
        Set-FakeMemoryHost -Status 'Stopped'
        Save-TestServer -Name mc2 -Game minecraft-java
        $r = Set-GameServerMemory -Name mc2 -MaxGB 6 -Confirm:$false
        $script:Calls | Should -Contain 'CreateContainer'
        $script:Calls | Should -Not -Contain 'start'
        $r.Message | Should -BeLike '*volgende start*'
    }
    It 'refuses less than the game needs, and more than the computer has' {
        Set-FakeMemoryHost -TotalGB 8
        Save-TestServer -Name ut2 -Game unturned
        { Set-GameServerMemory -Name ut2 -MaxGB 1 -Confirm:$false } | Should -Throw '*minstens 2 GB*'
        { Set-GameServerMemory -Name ut2 -MaxGB 8 -Confirm:$false } | Should -Throw '*hooguit 7 GB*'
    }
    It 'reports a server that does not start with the new limit' {
        Set-FakeMemoryHost -Status 'Running'
        Mock Wait-GsmServerHealthy -ModuleName GameServerManager -MockWith { $false }
        Save-TestServer -Name mc3 -Game minecraft-java
        { Set-GameServerMemory -Name mc3 -MaxGB 4 -Restart -Confirm:$false } | Should -Throw '*start niet goed op*'
        (Get-GsmLog -Server mc3 -Level ERROR | Where-Object action -eq 'Memory').result | Should -Be 'Failed'
    }
}

Describe 'New servers get the recommended limit' {
    It 'is in every built-in profile and at least the minimum' {
        InModuleScope GameServerManager {
            foreach ($p in Get-GameProfile) { [int]$p.RecommendedMemoryGB | Should -BeGreaterOrEqual ([int]$p.MinResources.MemoryGB) }
        }
    }
}

Describe 'Memory form on the server page' {
    BeforeAll {
        function global:New-PodeCsrfToken { 'tok' }
    }
    AfterAll { Remove-Item function:global:New-PodeCsrfToken -ErrorAction SilentlyContinue }
    It 'shows the limit and what is in use, and says when saving restarts the server' {
        $samples = @([pscustomobject]@{ Time = (Get-Date).AddMinutes(-1); CpuPercent = 5; MemoryMB = 1536; MemoryLimitMB = 4096 })
        $h = Get-GsmUsageHtml -Name 'mc' -Samples $samples -MaxMemoryGB 4 -MinMemoryGB 2 -RestartNeeded $true
        $h | Should -BeLike '*action="/servers/mc/memory"*name="maxMemory"*min="2"*value="4"*Opslaan en herstarten*'
        $h | Should -BeLike '*Nu in gebruik: <b>1.5 GB</b> van maximaal 4 GB*'
        $h | Should -BeLike '*confirm(*'
        Get-GsmUsageHtml -Name 'ut' -MaxMemoryGB 3 -RestartNeeded $false | Should -Not -BeLike '*herstarten*'
    }
}
