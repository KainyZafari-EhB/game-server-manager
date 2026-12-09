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
        $spec.MemoryLimitMB | Should -Be 3072
        $spec.Environment.MAX_MEMORY | Should -Be '2304M'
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
    It 'restarts with the newest version also when the image did not change' {
        $script:newId = 'sha256:old'
        $r = Update-GameServer -Name 'mc' -Confirm:$false
        $r.NewImage | Should -BeFalse
        $r.Message | Should -BeLike 'Bijgewerkt en herstart*klaar.'
        Should -Invoke Reset-GsmServerContainer -ModuleName GameServerManager -Times 0
        $actions | Should -Be @('Stop', 'Start')
        Should -Invoke Backup-GameServer -ModuleName GameServerManager -Times 1
    }
    It 'reports a failed start without a new image (nothing to roll back to) and names the back-up' {
        $script:newId = 'sha256:old'
        $script:healthy = $false
        { Update-GameServer -Name 'mc' -Confirm:$false } | Should -Throw '*pre-update.tar.gz*'
        Should -Invoke Reset-GsmServerContainer -ModuleName GameServerManager -Times 0
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).LastUpdate.Result | Should -Be 'Failed'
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

Describe 'Update-GameServer for a Steam game' {
    BeforeEach {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Container = 'gsm-ut'; Volume = 'gsm-ut-data'; DesiredState = 'Running'
                MemoryGB = 4; Password = $null; Ports = @(@{ Name = 'game'; HostPort = 27015; ContainerPort = 27015; Protocol = 'udp' }) })
        }
        # Installed build 100; after the start: what Steam managed to install.
        $script:manifest = @('"AppState"', '{', '  "buildid"  "100"', '  "TargetBuildID"  "200"', '  "StateFlags"  "6"', '}')
        $script:after = @('  "buildid"  "200"', '  "TargetBuildID"  "200"', '  "StateFlags"  "4"')
        $script:calls = [System.Collections.Generic.List[string]]::new()
        $script:actions = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            $script:calls.Add($kind)
            switch ($kind) {
                'ContainerImage' { 'sha256:same' }
                'PullImage' { [pscustomobject]@{ Id = 'sha256:same'; Pulled = $true } }
                'SteamManifest' { if ($script:calls -contains 'SteamPrepareUpdate') { $script:after } else { $script:manifest } }
            }
        }
        Mock Get-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'ut'; Status = 'Running' } }
        Mock Invoke-GsmServerAction -ModuleName GameServerManager -MockWith { $script:calls.Add($Action); $script:actions.Add($Action) }
        Mock Backup-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'ut-20261209-100000-pre-update.tar.gz' } }
        Mock Wait-GsmServerHealthy -ModuleName GameServerManager -MockWith { $true }
    }
    It 'puts the old manifest aside while stopped, restarts, and checks the new build' {
        $r = Update-GameServer -Name 'ut' -Confirm:$false
        $calls.IndexOf('SteamPrepareUpdate') | Should -BeGreaterThan $calls.IndexOf('Stop')
        $calls.IndexOf('SteamPrepareUpdate') | Should -BeLessThan $calls.IndexOf('Start')
        $r.OldBuild | Should -Be '100'
        $r.NewBuild | Should -Be '200'
        $r.Updated | Should -BeTrue
        $r.Message | Should -BeLike '*build 100 -> 200*'
    }
    It 'says so when Steam still did not install the newest build' {
        $script:after = $script:manifest
        { Update-GameServer -Name 'ut' -Confirm:$false } | Should -Throw '*Steam kon de spelbestanden niet bijwerken*vorige spelversie*'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'ut' }).LastUpdate.Result | Should -Be 'GameFailed'
        (Get-GsmLog -Server 'ut' | Where-Object action -eq 'Update' | Select-Object -First 1).level | Should -Be 'ERROR'
    }
}

Describe 'Test-GameServerUpdate' {
    BeforeEach {
        InModuleScope GameServerManager {
            Get-ChildItem (Get-GsmPath -Name Servers) -Filter *.json | Remove-Item
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Container = 'gsm-ut'; Volume = 'gsm-ut-data'; DesiredState = 'Running'; Ports = @() })
        }
        $script:remote = 'sha256:aaa'
        $script:latestBuild = '200'
        Mock Get-GsmRemoteImageDigest -ModuleName GameServerManager -MockWith { $script:remote }
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            switch ($kind) {
                'ImageDigests' { 'sha256:aaa'; 'ich777/steamcmd@sha256:aaa' }
                'SteamManifest' { '"buildid" "200"'; '"TargetBuildID" "200"'; '"StateFlags" "4"' }
                'SteamLatestBuild' { $script:latestBuild }
            }
        }
    }
    It 'finds nothing new when image and build are the newest' {
        $r = Test-GameServerUpdate -Name 'ut'
        $r.UpdateAvailable | Should -BeFalse
        $r.InstalledBuild | Should -Be '200'
        $r.Message | Should -BeLike '*heeft de nieuwste versie*'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'ut' }).UpdateCheck.Available | Should -BeFalse
    }
    It 'finds a new Steam build and a new image, and tells it only once per version' {
        $script:latestBuild = '300'
        $script:remote = 'sha256:bbb'
        $r = Test-GameServerUpdate -Name 'ut'
        $r.GameUpdate | Should -BeTrue
        $r.ImageUpdate | Should -BeTrue
        $r.Message | Should -BeLike '*Steam build 300, nu 200*Docker-image*Bijwerken*'
        Test-GameServerUpdate -Name 'ut' | Out-Null
        @(Get-GsmLog -Server 'ut' | Where-Object result -eq 'Available') | Should -HaveCount 1
        $script:latestBuild = '400'
        Test-GameServerUpdate -Name 'ut' | Out-Null
        @(Get-GsmLog -Server 'ut' | Where-Object result -eq 'Available') | Should -HaveCount 2
    }
    It 'reports a Steam update that failed when starting' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            if ($kind -eq 'SteamManifest') { '"buildid" "100"'; '"TargetBuildID" "200"'; '"StateFlags" "6"' }
        }
        $r = Test-GameServerUpdate -Name 'ut'
        $r.GameUpdate | Should -BeTrue
        $r.LatestBuild | Should -Be '200'
    }
    It 'keeps going when Docker Hub cannot be reached' {
        Mock Get-GsmRemoteImageDigest -ModuleName GameServerManager -MockWith { throw 'offline' }
        $r = Test-GameServerUpdate -Name 'ut'
        $r.ImageUpdate | Should -BeFalse
        $r.Error | Should -BeLike '*offline*'
    }
}

Describe 'Update check helpers' {
    It 'reads build, target and state from a Steam manifest' {
        $m = InModuleScope GameServerManager { ConvertFrom-GsmSteamManifest -Lines @('"AppState"', '{', '	"buildid"		"26627066"', '	"StateFlags"		"6"', '	"TargetBuildID"		"26977943"', '}') }
        $m.BuildId | Should -Be '26627066'
        $m.TargetBuildId | Should -Be '26977943'
        $m.Complete | Should -BeFalse
        InModuleScope GameServerManager { ConvertFrom-GsmSteamManifest -Lines @() } | Should -BeNullOrEmpty
    }
    It 'knows an image is current by its id or one of its digests' {
        InModuleScope GameServerManager { Test-GsmImageCurrent -Digests @('sha256:e528') -Remote 'sha256:e528' } | Should -BeTrue
        InModuleScope GameServerManager { Test-GsmImageCurrent -Digests @('sha256:x', 'itzg/minecraft-server@sha256:b660') -Remote 'sha256:b660' } | Should -BeTrue
        InModuleScope GameServerManager { Test-GsmImageCurrent -Digests @('sha256:e528') -Remote 'sha256:b660' } | Should -BeFalse
    }
    It 'asks Docker Hub for the right repository, and skips other registries' {
        Mock Invoke-RestMethod -ModuleName GameServerManager -MockWith { $script:tokenUri = $Uri; [pscustomobject]@{ token = 't' } }
        Mock Invoke-WebRequest -ModuleName GameServerManager -MockWith { $script:headUri = $Uri; [pscustomobject]@{ Headers = @{ 'Docker-Content-Digest' = @('sha256:abc') } } }
        InModuleScope GameServerManager { Get-GsmRemoteImageDigest -Image 'alpine:3.20' } | Should -Be 'sha256:abc'
        "$tokenUri" | Should -BeLike '*repository:library/alpine:pull'
        "$headUri" | Should -Be 'https://registry-1.docker.io/v2/library/alpine/manifests/3.20'
        InModuleScope GameServerManager { Get-GsmRemoteImageDigest -Image 'itzg/minecraft-server' } | Out-Null
        "$headUri" | Should -Be 'https://registry-1.docker.io/v2/itzg/minecraft-server/manifests/latest'
        InModuleScope GameServerManager { Get-GsmRemoteImageDigest -Image 'ghcr.io/x/y:1' } | Should -BeNullOrEmpty
    }
    It 'reads a Steam build from the volume only for games with a Steam key' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { '"buildid" "5"'; '"StateFlags" "4"' }
        InModuleScope GameServerManager {
            $rec = [pscustomobject]@{ Host = 'local'; Volume = 'v' }
            (Get-GsmSteamBuild -Record $rec -GameProfile (Get-GameProfile -Id unturned)).BuildId | Should -Be '5'
            Get-GsmSteamBuild -Record $rec -GameProfile (Get-GameProfile -Id minecraft-java) | Should -BeNullOrEmpty
        }
    }
    It 'writes one sentence about what is new' {
        InModuleScope GameServerManager {
            $c = [pscustomobject]@{ Image = [pscustomobject]@{ Available = $false }; Game = [pscustomobject]@{ Available = $false; Failed = $true; Installed = '1'; Latest = '2' } }
            Get-GsmUpdateMessage -Name 'ut' -Check $c -Image 'x' | Should -BeLike '*spelupdate bij het starten is mislukt*'
        }
    }
}
