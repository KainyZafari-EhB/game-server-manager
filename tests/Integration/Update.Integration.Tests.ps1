# Integration test of Update-GameServer against real Docker, with a tiny game built here: three
# versions of a local image. v2 works; v3 deletes the world and crashes, so the update must be
# rolled back to v2 with the world as it was. Run with: ./Invoke-Tests.ps1 -Integration
BeforeDiscovery {
    $script:dockerOk = $false
    try { $null = & docker version --format '{{.Server.Version}}' 2>$null; $script:dockerOk = ($LASTEXITCODE -eq 0) } catch { }
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:name = 'it-upd-' + (Get-Random -Maximum 99999)
    $script:container = "gsm-$name"
    $script:image = "gsm-it-updtest-$(Get-Random -Maximum 99999):latest"
    # A "game": writes its version, says READY and waits; stops cleanly on SIGTERM.
    function Build-Version {
        param([string]$Version, [string]$Start)
        $dockerfile = "FROM alpine:3.20`nCMD [`"sh`", `"-c`", `"trap 'exit 0' TERM; $Start & wait`"]"
        $dockerfile | & docker build -q -t $image - | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "docker build $Version mislukt" }
        (& docker image inspect -f '{{.Id}}' $image).Trim()
    }
    $script:v1 = Build-Version 'v1' 'echo v1 > /data/version; touch /data/world.txt; echo READY v1; while true; do sleep 1; done'
    $profilePath = Join-Path (Initialize-GsmConfig) 'profiles' 'updtest.psd1'
    @"
@{ Id = 'updtest'; DisplayName = 'Update test'; Image = '$image'; DataPath = '/data'; ReadyPattern = 'READY'
   Ports = @(@{ Name = 'game'; ContainerPort = 7777; Protocol = 'tcp'; DefaultHostPort = 28777 })
   MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 }; StartupTimeoutSeconds = 20 }
"@ | Set-Content $profilePath
    function Get-DataFile { param($File) & docker run --rm -v "gsm-$($name)-data:/d:ro" alpine:3.20 cat "/d/$File" 2>$null }
}

AfterAll {
    if (Get-GameServer | Where-Object Name -eq $name) { Remove-GameServer -Name $name -RemoveBackups -Confirm:$false }
    & docker rmi -f $image "gsm-image/$($name):previous" "gsm-image/$($name):current" 2>$null | Out-Null
    Clear-GsmTestEnvironment
}

Describe 'Update-GameServer on real Docker' -Tag 'Integration' -Skip:(-not $dockerOk) {
    It 'creates the server with version 1' {
        (New-GameServer -Name $name -Game 'updtest' -HostName 'local').Status | Should -Be 'Running'
        Start-Sleep -Seconds 2
        Get-DataFile 'version' | Should -Be 'v1'
        & docker exec $container sh -c 'echo mijn-wereld > /data/world.txt'
        (& docker image inspect -f '{{.Id}}' "gsm-image/$($name):current") | Should -Be $v1   # its own tag keeps v1 on the host
    }
    It 'says there is nothing to do when the image did not change' {
        (Update-GameServer -Name $name -Confirm:$false).Updated | Should -BeFalse
    }
    It 'updates to a working version 2 and keeps the world' {
        $script:v2 = Build-Version 'v2' 'echo v2 > /data/version; echo READY v2; while true; do sleep 1; done'
        $r = Update-GameServer -Name $name -Confirm:$false
        $r.Updated | Should -BeTrue
        & docker inspect -f '{{.Image}}' $container | Should -Be $v2
        Get-DataFile 'version' | Should -Be 'v2'
        Get-DataFile 'world.txt' | Should -Be 'mijn-wereld'
        (Get-GameServer -Name $name).Status | Should -Be 'Running'
        (Get-GameServerBackup -Name $name).Label | Should -Contain 'pre-update'
    }
    It 'rolls a broken version 3 back to version 2, with the world from before' {
        $null = Build-Version 'v3' 'rm -f /data/world.txt; echo v3 > /data/version; echo starting v3; exit 1'
        { Update-GameServer -Name $name -Confirm:$false -WarningAction SilentlyContinue } | Should -Throw '*teruggezet*'
        & docker inspect -f '{{.Image}}' $container | Should -Be $v2
        Get-DataFile 'world.txt' | Should -Be 'mijn-wereld'
        (Get-GameServer -Name $name).Status | Should -BeIn 'Running', 'Recovered'
        (Test-GameServerHealth -Name $name).Ready | Should -BeTrue
        (Get-GameServer -Name $name).LastUpdate.Result | Should -Be 'RolledBack'
        (Get-GsmLog -Server $name | Where-Object { $_.action -eq 'Update' -and $_.result -eq 'RolledBack' }) | Should -Not -BeNullOrEmpty
    }
    It 'removes the server and its own image tags' {
        Remove-GameServer -Name $name -RemoveBackups -Confirm:$false
        & docker image ls -q "gsm-image/$name" | Should -BeNullOrEmpty
    }
}
