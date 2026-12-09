# Integration test over PowerShell Remoting via SSH against a simulated second host:
# a container with its own Docker daemon, sshd and pwsh (see RemoteHost/Dockerfile).
# Run with: ./Invoke-Tests.ps1 -Integration   (builds the image the first time)
BeforeDiscovery {
    $script:dockerOk = $false
    try { $null = & docker version --format '{{.Server.Version}}' 2>$null; $script:dockerOk = ($LASTEXITCODE -eq 0) } catch { }
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:work = Join-Path ([IO.Path]::GetTempPath()) ('gsm-remote-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $work | Out-Null
    $script:key = Join-Path $work 'id_test'
    & ssh-keygen -q -t ed25519 -N '' -C gsm-test -f $key
    & docker build -q -t gsm-remote-host (Join-Path $PSScriptRoot 'RemoteHost') | Out-Null
    $script:hostContainer = 'gsm-it-remote-' + (Get-Random -Maximum 99999)
    & docker run -d --privileged --name $hostContainer -e ("AUTHORIZED_KEY=" + (Get-Content "$key.pub")) gsm-remote-host | Out-Null
    $script:ip = (& docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' $hostContainer).Trim()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do { Start-Sleep 1; & docker exec $hostContainer docker info *> $null } until ($LASTEXITCODE -eq 0 -or $sw.Elapsed.TotalSeconds -gt 60)

    $settingsFile = Join-Path (Initialize-GsmConfig) 'settings.json'
    $s = Get-Content $settingsFile | ConvertFrom-Json -AsHashtable
    $s.Ssh = @{ Options = @{ StrictHostKeyChecking = 'accept-new'; UserKnownHostsFile = (Join-Path $work 'known_hosts') } }
    $s | ConvertTo-Json -Depth 5 | Set-Content $settingsFile
    Add-GsmHost -Name 'remote1' -Address $ip -Transport SSH -User 'root' -KeyFile $key | Out-Null
    $script:name = 'it-rmc-' + (Get-Random -Maximum 99999)
}

AfterAll {
    & docker rm -f $hostContainer *> $null
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    Clear-GsmTestEnvironment
}

Describe 'Second host over SSH' -Tag 'Integration' -Skip:(-not $dockerOk) {
    It 'reaches both hosts in parallel' {
        $r = Test-GsmHost
        ($r | Where-Object Host -eq 'remote1').Online | Should -BeTrue
        ($r | Where-Object Host -eq 'local').Online | Should -BeTrue
    }
    It 'installs a server on the remote host (not locally)' {
        (New-GameServer -Name $name -Game 'minecraft-java' -HostName 'remote1').Status | Should -Be 'Running'
        & docker exec $hostContainer docker ps --format '{{.Names}}' | Should -Contain "gsm-$name"
        & docker ps --format '{{.Names}}' | Should -Not -Contain "gsm-$name"
    }
    It 'becomes healthy and answers console commands' {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        do { Start-Sleep 3 } until ((Test-GameServerHealth -Name $name).Healthy -or $sw.Elapsed.TotalSeconds -gt 300)
        (Test-GameServerHealth -Name $name).Healthy | Should -BeTrue
        Send-GameServerCommand -Name $name -Command 'list' | Should -BeLike '*players online*'
    }
    It 'restarts a crash on the remote host' {
        & docker exec $hostContainer docker kill "gsm-$name" | Out-Null
        (Invoke-GameServerMonitor -WarningAction SilentlyContinue | Where-Object Name -eq $name).Action | Should -Be 'Restart'
    }
    It 'reports Unknown (not an error) when the host is unreachable' {
        & docker pause $hostContainer | Out-Null
        try { (Get-GameServer -Name $name).Status | Should -Be 'Unknown' }
        finally { & docker unpause $hostContainer | Out-Null }
    }
    It 'removes the server from the remote host' {
        Start-Sleep 20
        Remove-GameServer -Name $name -RemoveBackups -Confirm:$false
        & docker exec $hostContainer docker ps -a --format '{{.Names}}' | Should -Not -Contain "gsm-$name"
    }
}

Describe 'Back-ups copied to the second host' -Tag 'Integration' -Skip:(-not $dockerOk) {
    BeforeAll {
        # A tiny "game" on the local host, so the test is about the copy, not the game.
        $script:local = 'it-cpy-' + (Get-Random -Maximum 99999)
        @"
@{ Id = 'copytest'; DisplayName = 'Copy test'; Image = 'alpine:3.20'; DataPath = '/data'; ReadyPattern = 'READY'
   Entrypoint = 'sh'; Command = @('-c', 'trap ''exit 0'' TERM; echo READY; while true; do sleep 1; done')
   Ports = @(@{ Name = 'game'; ContainerPort = 7777; Protocol = 'tcp'; DefaultHostPort = 28877 })
   MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 }; StartupTimeoutSeconds = 20 }
"@ | Set-Content (Join-Path (Initialize-GsmConfig) 'profiles' 'copytest.psd1')
        New-GameServer -Name $local -Game 'copytest' -HostName 'local' | Out-Null
        # A world of 20 MB random data: several chunks, and a real check of the SHA-256.
        & docker exec "gsm-$local" sh -c 'head -c 20000000 /dev/urandom > /data/world.bin; echo mijn-wereld > /data/world.txt'
        $script:worldHash = (& docker exec "gsm-$local" sha256sum /data/world.bin).Split(' ')[0]
    }
    AfterAll {
        if (Get-GameServer | Where-Object Name -eq $local) { Remove-GameServer -Name $local -RemoveBackups -Confirm:$false }
    }
    It 'copies every back-up to the second host once it is set' {
        Set-GameServerBackup -Name $local -CopyToHost 'remote1' -Confirm:$false | Out-Null
        $b = Backup-GameServer -Name $local -Confirm:$false
        $copy = Get-GameServerBackup -Name $local -HostName 'remote1'
        $copy.Name | Should -Be $b.Name
        $copy.SizeMB | Should -Be $b.SizeMB
        & docker exec $hostContainer docker volume ls -q | Should -Contain 'gsm-backups'
    }
    It 'gets the world back from the copy after the local back-ups are lost' {
        $name = (Get-GameServerBackup -Name $local -HostName 'remote1').Name
        & docker run --rm -v gsm-backups:/b alpine:3.20 rm -rf "/b/$local"
        & docker exec "gsm-$local" sh -c 'rm -f /data/world.bin /data/world.txt'
        Get-GameServerBackup -Name $local | Should -BeNullOrEmpty
        Restore-GameServer -Name $local -Backup $name -FromHost 'remote1' -Confirm:$false | Out-Null
        (& docker exec "gsm-$local" sha256sum /data/world.bin).Split(' ')[0] | Should -Be $worldHash
        & docker exec "gsm-$local" cat /data/world.txt | Should -Be 'mijn-wereld'
    }
    It 'removing the server also removes its copies' {
        Remove-GameServer -Name $local -RemoveBackups -Confirm:$false
        & docker exec $hostContainer docker run --rm -v gsm-backups:/b alpine:3.20 ls /b | Should -Not -Contain $local
    }
}

Describe 'Moving a server between hosts' -Tag 'Integration' -Skip:(-not $dockerOk) {
    BeforeAll {
        $script:mv = 'it-mov-' + (Get-Random -Maximum 99999)
        New-GameServer -Name $mv -Game 'copytest' -HostName 'local' | Out-Null
        & docker exec "gsm-$mv" sh -c 'head -c 5000000 /dev/urandom > /data/world.bin'
        $script:mvHash = (& docker exec "gsm-$mv" sha256sum /data/world.bin).Split(' ')[0]
    }
    AfterAll {
        if (Get-GameServer | Where-Object Name -eq $mv) { Remove-GameServer -Name $mv -RemoveBackups -Confirm:$false }
        & docker volume rm "gsm-$mv-data" *> $null
    }
    It 'moves a running server with its world to the second host' {
        $s = Move-GameServer -Name $mv -DestinationHost 'remote1' -Confirm:$false
        $s.Host | Should -Be 'remote1'
        $s.Status | Should -Be 'Running'
        (& docker exec $hostContainer docker exec "gsm-$mv" sha256sum /data/world.bin).Split(' ')[0] | Should -Be $mvHash
        & docker ps -a --format '{{.Names}}' | Should -Not -Contain "gsm-$mv"
        & docker volume ls -q | Should -Not -Contain "gsm-$mv-data"
        (Test-GameServerHealth -Name $mv).Healthy | Should -BeTrue
    }
    It 'moves it back, also when it is stopped' {
        Stop-GameServer -Name $mv | Out-Null
        $s = Move-GameServer -Name $mv -DestinationHost 'local' -Confirm:$false
        $s.Host | Should -Be 'local'
        $s.Status | Should -Be 'Stopped'
        & docker run --rm -v "gsm-$($mv)-data:/d:ro" alpine:3.20 sha256sum /d/world.bin | ForEach-Object { $_.Split(' ')[0] } | Should -Be $mvHash
        & docker exec $hostContainer docker ps -a --format '{{.Names}}' | Should -Not -Contain "gsm-$mv"
    }
    It 'leaves everything on the old host when the new one cannot take it' {
        & docker exec $hostContainer docker volume create "gsm-$mv-data" | Out-Null
        { Move-GameServer -Name $mv -DestinationHost 'remote1' -Confirm:$false -WarningAction SilentlyContinue } | Should -Throw '*niet overschreven*'
        (Get-GameServer -Name $mv).Host | Should -Be 'local'
        & docker exec $hostContainer docker volume rm "gsm-$mv-data" | Out-Null
    }
}
