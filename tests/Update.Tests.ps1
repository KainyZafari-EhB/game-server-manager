# Updates with rollback: the container spec, the helpers, and Update-GameServer with Docker mocked.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    function Save-TestServer {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; Volume = 'gsm-mc-data'; DesiredState = 'Running'
                MemoryGB = 3; Password = $null; Ports = @(@{ Name = 'game'; HostPort = 25570; ContainerPort = 25565; Protocol = 'tcp' }) })
        }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'New-GsmContainerSpec' {
    It 'builds the container from the profile, with ports, memory and labels' {
        $spec = InModuleScope GameServerManager {
            New-GsmContainerSpec -Name 'mc' -GameProfile (Get-GameProfile -Id minecraft-java) -MemoryGB 3 -Ports @([pscustomobject]@{ HostPort = 25570; ContainerPort = 25565; Protocol = 'tcp' })
        }
        $spec.Image | Should -Be 'itzg/minecraft-server:latest'
        $spec.Pull | Should -BeTrue
        $spec.Ports | Should -Be @('25570:25565/tcp')
        $spec.Environment.MEMORY | Should -Be '3G'
        $spec.Labels.'gsm.game' | Should -Be 'minecraft-java'
        $spec.Volume | Should -Be 'gsm-mc-data'
        $spec.KeepAs | Should -Be 'gsm-image/mc:current'   # keeps the image on the host, for a rollback
    }
    It 'can use another, local image (the rollback copy)' {
        $spec = InModuleScope GameServerManager { New-GsmContainerSpec -Name 'mc' -GameProfile (Get-GameProfile -Id minecraft-java) -Image 'gsm-image/mc:previous' -NoPull }
        $spec.Image | Should -Be 'gsm-image/mc:previous'
        $spec.Pull | Should -BeFalse
    }
}

Describe 'Get-GsmImageTag' {
    It 'names the server''s own image tags' {
        InModuleScope GameServerManager { Get-GsmImageTag -Name 'mc' } | Should -Be 'gsm-image/mc:current'
        InModuleScope GameServerManager { Get-GsmImageTag -Name 'mc' -Which previous } | Should -Be 'gsm-image/mc:previous'
    }
}

Describe 'Reset-GsmServerContainer' {
    It 'removes the old container (not the world) and creates the new one' {
        Save-TestServer
        $script:calls = [System.Collections.Generic.List[object]]::new()
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            $script:calls.Add([pscustomobject]@{ Kind = $kind; Args = $ArgumentList })
            if ($kind -eq 'CreateContainer') { 'newid' }
        }
        InModuleScope GameServerManager { Reset-GsmServerContainer -Record (Get-GsmServerRecord -Name 'mc') -GameProfile (Get-GameProfile -Id minecraft-java) -Image 'x/y:2' -NoPull }
        $calls.Kind | Should -Be @('RemoveContainer', 'CreateContainer')
        $calls[0].Args[2] | Should -BeFalse   # keep the volume
        $calls[1].Args[0].Image | Should -Be 'x/y:2'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).ContainerId | Should -Be 'newid'
    }
}

Describe 'Wait-GsmServerHealthy' {
    BeforeAll { Mock Start-Sleep -ModuleName GameServerManager -MockWith { } }
    It 'is true once ready, false when the container stopped' {
        Save-TestServer
        $script:n = 0
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { $script:n++; [pscustomobject]@{ Running = $true; Ready = ($script:n -ge 3) } }
        InModuleScope GameServerManager { Wait-GsmServerHealthy -Record (Get-GsmServerRecord -Name 'mc') -GameProfile (Get-GameProfile -Id minecraft-java) } | Should -BeTrue
        $script:n | Should -Be 3
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Running = $false; Ready = $false } }
        InModuleScope GameServerManager { Wait-GsmServerHealthy -Record (Get-GsmServerRecord -Name 'mc') -GameProfile (Get-GameProfile -Id minecraft-java) } | Should -BeFalse
    }
    It 'gives up after the timeout' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Running = $true; Ready = $false } }
        InModuleScope GameServerManager { Wait-GsmServerHealthy -Record (Get-GsmServerRecord -Name 'mc') -GameProfile (Get-GameProfile -Id minecraft-java) -TimeoutSeconds 0 } | Should -BeFalse
    }
}

Describe 'Update-GameServer' {
    BeforeEach {
        Save-TestServer
        $script:newId = 'sha256:new'
        $script:healthy = $true
        $script:resets = [System.Collections.Generic.List[string]]::new()
        $script:actions = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            switch ($kind) {
                'ContainerImage' { 'sha256:old' }
                'PullImage' { [pscustomobject]@{ Id = $script:newId; Pulled = $true } }
            }
        }
        Mock Get-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'mc'; Status = 'Running' } }
        Mock Invoke-GsmServerAction -ModuleName GameServerManager -MockWith { $script:actions.Add($Action) }
        Mock Backup-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'mc-20261209-100000-pre-update.tar.gz' } }
        Mock Reset-GsmServerContainer -ModuleName GameServerManager -MockWith { $script:resets.Add($Image) }
        Mock Wait-GsmServerHealthy -ModuleName GameServerManager -MockWith { $script:healthy }
        Mock Restore-GameServer -ModuleName GameServerManager -MockWith { }
    }
    It 'does nothing when the image did not change' {
        $script:newId = 'sha256:old'
        $r = Update-GameServer -Name 'mc' -Confirm:$false
        $r.Updated | Should -BeFalse
        $r.Message | Should -Be 'Al de nieuwste versie.'
        Should -Invoke Reset-GsmServerContainer -ModuleName GameServerManager -Times 0
    }
    It 'keeps the old image, backs up, recreates with the new image and checks it' {
        $r = Update-GameServer -Name 'mc' -Confirm:$false
        $r.Updated | Should -BeTrue
        Should -Invoke Invoke-GsmOnSingleHost -ModuleName GameServerManager -ParameterFilter { $ArgumentList[0] -eq 'sha256:old' -and $ArgumentList[1] -eq 'gsm-image/mc:previous' }
        Should -Invoke Backup-GameServer -ModuleName GameServerManager -ParameterFilter { $Label -eq 'pre-update' -and $NoPrune }
        $resets | Should -Be @('itzg/minecraft-server:latest')
        $actions | Should -Be @('Stop', 'Start')
        $rec = InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }
        $rec.LastUpdate.Result | Should -Be 'Success'
        $rec.LastUpdate.To | Should -Be 'sha256:new'
        (Get-GsmLog -Server 'mc' | Where-Object action -eq 'Update' | Select-Object -First 1).result | Should -Be 'Success'
    }
    It 'rolls back to the kept image and the pre-update world when the new version does not start' {
        $script:healthy = $false
        { Update-GameServer -Name 'mc' -Confirm:$false -WarningAction SilentlyContinue } | Should -Throw '*teruggezet*'
        $resets | Should -Be @('itzg/minecraft-server:latest', 'gsm-image/mc:previous')
        Should -Invoke Restore-GameServer -ModuleName GameServerManager -ParameterFilter { $Backup -eq 'mc-20261209-100000-pre-update.tar.gz' -and $NoSafetyBackup }
        $actions[-1] | Should -Be 'Start'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).LastUpdate.Result | Should -Be 'RolledBack'
        (Get-GsmLog -Server 'mc' | Where-Object action -eq 'Update' | Select-Object -First 1).result | Should -Be 'RolledBack'
    }
    It 'starts a stopped server only for the check and stops it again' {
        Mock Get-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'mc'; Status = 'Stopped' } }
        (Update-GameServer -Name 'mc' -Confirm:$false).Updated | Should -BeTrue
        $actions | Should -Be @('Start', 'Stop')
    }
    It 'does not update when the back-up beforehand fails, and starts the server again' {
        Mock Backup-GameServer -ModuleName GameServerManager -MockWith { throw 'schijf vol' }
        { Update-GameServer -Name 'mc' -Confirm:$false } | Should -Throw '*back-up vooraf mislukt*'
        Should -Invoke Reset-GsmServerContainer -ModuleName GameServerManager -Times 0
        $actions | Should -Be @('Stop', 'Start')
    }
    It 'refuses a server without container' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { $null }
        { Update-GameServer -Name 'mc' -Confirm:$false } | Should -Throw '*bestaat niet*'
    }
}
