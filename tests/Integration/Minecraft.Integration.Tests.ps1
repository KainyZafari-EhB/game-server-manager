# Integration test against real Docker on this machine (host 'local').
# Run with: ./Invoke-Tests.ps1 -Integration   (downloads itzg/minecraft-server, ~1-3 min)
BeforeDiscovery {
    $script:dockerOk = $false
    try { $null = & docker version --format '{{.Server.Version}}' 2>$null; $script:dockerOk = ($LASTEXITCODE -eq 0) } catch { }
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:name = 'it-mc-' + (Get-Random -Maximum 99999)
    $script:container = "gsm-$name"
    function Wait-Healthy { param([int]$Seconds = 240)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        do { if ((Test-GameServerHealth -Name $name).Healthy) { return $true }; Start-Sleep 3 } while ($sw.Elapsed.TotalSeconds -lt $Seconds)
        $false
    }
}

AfterAll {
    if (Get-GameServer | Where-Object Name -eq $name) { Remove-GameServer -Name $name -RemoveBackups -Confirm:$false }
    Clear-GsmTestEnvironment
}

Describe 'Minecraft on real Docker' -Tag 'Integration' -Skip:(-not $dockerOk) {
    It 'installs and starts the server' {
        (New-GameServer -Name $name -Game 'minecraft-java' -HostName 'local').Status | Should -Be 'Running'
    }
    It 'becomes healthy (ready line seen)' {
        Wait-Healthy | Should -BeTrue
    }
    It 'answers console commands' {
        Send-GameServerCommand -Name $name -Command 'list' | Should -BeLike '*players online*'
    }
    It 'backs up and restores the world' {
        $b = Backup-GameServer -Name $name
        $b.SizeMB | Should -BeGreaterThan 0
        & docker exec $container rm /data/world/level.dat
        Restore-GameServer -Name $name -Backup $b.Name -Confirm:$false | Out-Null
        & docker exec $container test -f /data/world/level.dat
        $LASTEXITCODE | Should -Be 0
        (Get-GameServerBackup -Name $name).Label | Should -Contain 'pre-restore'
    }
    It 'recreates the container on an update (-Force) and keeps the world' {
        $r = Update-GameServer -Name $name -Force -Confirm:$false
        $r.Updated | Should -BeTrue
        (Test-GameServerHealth -Name $name).Healthy | Should -BeTrue
        & docker exec $container test -f /data/world/level.dat
        $LASTEXITCODE | Should -Be 0
        (Get-GameServerBackup -Name $name).Label | Should -Contain 'pre-update'
    }
    It 'reports Stopped (not Crashed) after a normal stop' {
        Stop-GameServer -Name $name
        $s = Get-GameServer -Name $name
        $s.Status | Should -Be 'Stopped'
        $s.ExitCode | Should -Be 0   # clean shutdown, not killed after the timeout
    }
    It 'detects a crash and the monitor restarts it' {
        Start-GameServer -Name $name
        Wait-Healthy | Should -BeTrue
        & docker kill $container | Out-Null
        (Get-GameServer -Name $name).Status | Should -Be 'Crashed'
        (Invoke-GameServerMonitor -WarningAction SilentlyContinue | Where-Object Name -eq $name).Action | Should -Be 'Restart'
        (Get-GameServer -Name $name).Status | Should -Be 'Recovered'
    }
    It 'removes container and data' {
        Remove-GameServer -Name $name -RemoveBackups -Confirm:$false
        & docker ps -a -q --filter "name=^$container$" | Should -BeNullOrEmpty
        & docker volume ls -q --filter "name=^$container-data$" | Should -BeNullOrEmpty
    }
}
