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
    It 'runs every action button with a syntax the server understands' {
        $values = @{ player = 'NiemandOnline'; item = 'diamond'; amount = 1; mode = 'creative'; target = '0 80 0'; weather = 'clear'; level = 'normal'; text = 'Test vanuit de knoppen'; reason = 'test' }
        foreach ($a in (Get-GameProfile -Id minecraft-java).Actions) {
            $answer = "$(Invoke-GameServerAction -Name $name -Action $a.Id -Values $values -Confirm:$false)"
            $answer | Should -Not -BeLike '*Unknown or incomplete command*' -Because "knop '$($a.Id)'"
            $answer | Should -Not -BeLike '*Incorrect argument*' -Because "knop '$($a.Id)'"
        }
        Invoke-GameServerAction -Name $name -Action 'players' | Should -BeLike '*players online*'
        Invoke-GameServerAction -Name $name -Action 'pardon' -Values @{ player = 'NiemandOnline' } -Confirm:$false | Out-Null
    }
    It 'makes the item list from the server itself, and gives an item picked from it' {
        $items = @(Get-GameServerCatalog -Name $name -Catalog item -Refresh)
        $items.Count | Should -BeGreaterThan 1000
        ($items | Where-Object Id -eq 'diamond_sword').Name | Should -Be 'Diamond Sword'
        $items.Id | Should -Not -Contain 'air'
        # As the search list fills it in: "Name (id)". No player online, but the item is accepted.
        "$(Invoke-GameServerAction -Name $name -Action give -Values @{ player = 'NiemandOnline'; item = 'Diamond Sword (diamond_sword)'; amount = 1 })" | Should -BeLike '*No player was found*'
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
    It 'never uses more memory than its limit, and Java starts small and may grow under it' {
        # New server without -MemoryGB: the recommended 4 GB.
        & docker inspect -f '{{.HostConfig.Memory}} {{.HostConfig.MemorySwap}}' $container | Should -Be "$(4GB) $(4GB)"
        $java = "$(& docker exec $container sh -c 'cat /proc/$(pgrep -f -o java)/cmdline | tr \\0 \\040')"
        $java | Should -BeLike '*-Xms1024M*'
        $java | Should -BeLike '*-Xmx3072M*'
        $java | Should -BeLike '*G1PeriodicGCInterval=60000*'
    }
    It 'changes the limit of a running server: same game version, world kept, ready again' {
        $before = "$(& docker inspect -f '{{.Image}}' $container)"
        $r = Set-GameServerMemory -Name $name -MaxGB 3 -Restart -Confirm:$false
        $r.Restarted | Should -BeTrue
        (Test-GameServerHealth -Name $name).Healthy | Should -BeTrue
        & docker inspect -f '{{.HostConfig.Memory}}' $container | Should -Be "$(3GB)"
        "$(& docker inspect -f '{{.Image}}' $container)" | Should -Be $before
        "$(& docker exec $container sh -c 'cat /proc/$(pgrep -f -o java)/cmdline | tr \\0 \\040')" | Should -BeLike '*-Xmx2304M*'
        & docker exec $container test -f /data/world/level.dat
        $LASTEXITCODE | Should -Be 0
        (Get-GameServer -Name $name).MaxMemoryGB | Should -Be 3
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
