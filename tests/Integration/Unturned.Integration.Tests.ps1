# Integration test against real Docker: an Unturned server with a password and cheats.
# The game itself (about 1.5 GB) is downloaded with SteamCMD on the first start, so this takes
# several minutes. Uses port 27115/27116, so it does not clash with a server on 27015.
# Run with: ./Invoke-Tests.ps1 -Integration
BeforeDiscovery {
    $script:dockerOk = $false
    try { $null = & docker version --format '{{.Server.Version}}' 2>$null; $script:dockerOk = ($LASTEXITCODE -eq 0) } catch { }
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:name = 'it-ut-' + (Get-Random -Maximum 99999)
    $script:container = "gsm-$name"
    $script:gamePort = 27115
    function Wait-Healthy { param([int]$Seconds = 1200)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        do { if ((Test-GameServerHealth -Name $name).Healthy) { return $true }; Start-Sleep 5 } while ($sw.Elapsed.TotalSeconds -lt $Seconds)
        $false
    }
    function Get-CommandsDat { & docker exec $container sh -c 'cat /serverdata/serverfiles/Servers/Default/Server/Commands.dat' 2>$null }

    # Steam server query (A2S_INFO), as the server list in the game does it. Returns the server
    # name, player counts and whether a password is needed. Retries: the query port opens a bit
    # after the ready line.
    function Get-A2SInfo {
        param([int]$Port, [int]$Tries = 20)
        $request = [byte[]](0xFF, 0xFF, 0xFF, 0xFF, 0x54) + [Text.Encoding]::ASCII.GetBytes("Source Engine Query`0")
        for ($t = 0; $t -lt $Tries; $t++) {
            $udp = [System.Net.Sockets.UdpClient]::new()
            $udp.Client.ReceiveTimeout = 2000
            try {
                $udp.Connect('127.0.0.1', $Port)
                $null = $udp.Send($request, $request.Length)
                $ep = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
                $data = $udp.Receive([ref]$ep)
                if ($data[4] -eq 0x41) {   # challenge: ask again with the 4 challenge bytes
                    $again = $request + $data[5..8]
                    $null = $udp.Send($again, $again.Length)
                    $data = $udp.Receive([ref]$ep)
                }
                if ($data[4] -ne 0x49) { throw "Onverwacht antwoord 0x$($data[4].ToString('X2'))" }
                # Header (4), type (1), protocol (1), then four zero-terminated strings:
                # name, map, folder, game. (A plain loop: a script block would count in its own scope.)
                $i = 6
                $strings = foreach ($n in 1..4) {
                    $start = $i
                    while ($data[$i] -ne 0) { $i++ }
                    [Text.Encoding]::UTF8.GetString($data, $start, $i - $start)
                    $i++
                }
                $serverName, $map = $strings[0], $strings[1]
                $i += 2   # Steam app id (short)
                return [pscustomobject]@{
                    Name = $serverName; Map = $map; Players = $data[$i]; MaxPlayers = $data[$i + 1]
                    Password = [bool]$data[$i + 5]   # after bots, server type, environment
                }
            }
            catch { Start-Sleep 3 }
            finally { $udp.Dispose() }
        }
        throw "Geen antwoord op de Steam-query op poort $Port."
    }
}

AfterAll {
    if (Get-GameServer | Where-Object Name -eq $name) { Remove-GameServer -Name $name -RemoveBackups -Confirm:$false }
    Clear-GsmTestEnvironment
}

Describe 'Unturned on real Docker' -Tag 'Integration' -Skip:(-not $dockerOk) {
    It 'installs and starts the server with a password and cheats' {
        $s = New-GameServer -Name $name -Game 'unturned' -HostName 'local' -Port @{ game = $gamePort } -Cheats `
            -Password (ConvertTo-SecureString 'Test-Wachtwoord1' -AsPlainText -Force)
        $s.Status | Should -Be 'Running'
        $s.Ports | Should -Be "udp/$gamePort, udp/$($gamePort + 1)"
    }

    It 'publishes both UDP ports (query and game traffic)' {
        $published = & docker port $container
        $published | Should -Contain "27015/udp -> 0.0.0.0:$gamePort"
        $published | Should -Contain "27016/udp -> 0.0.0.0:$($gamePort + 1)"
    }

    It 'becomes healthy after downloading the game (ready line seen)' {
        Wait-Healthy | Should -BeTrue
    }

    It 'writes the password and cheats into Commands.dat' {
        $dat = Get-CommandsDat
        $dat | Should -Contain 'Password Test-Wachtwoord1'
        $dat | Should -Contain 'Cheats'
    }

    It 'answers the Steam server query and asks players for the password' {
        $info = Get-A2SInfo -Port $gamePort
        $info.Password | Should -BeTrue
        $info.Players | Should -Be 0
        $info.MaxPlayers | Should -BeGreaterThan 0
    }

    It 'answers the module''s own Steam query the same way' {
        $q = Test-GameServerQuery -Name $name
        $q.Responding | Should -BeTrue
        $q.PasswordRequired | Should -BeTrue
        $q.Port | Should -Be $gamePort
        $q.MaxPlayers | Should -Be (Get-A2SInfo -Port $gamePort).MaxPlayers
    }

    It 'the monitor asks the query and shows the players' {
        $m = Invoke-GameServerMonitor | Where-Object Name -eq $name
        $m.Status | Should -Be 'Healthy'
        $m.Players | Should -Be 0
        (Get-GameServer -Name $name).Players | Should -Match '^0/\d+$'
    }

    It 'notices a server that hangs (container runs, game does not answer) and restarts it' {
        $file = Join-Path $env:GSM_HOME 'settings.json'
        $settings = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
        $settings.Query = @{ WarnAfter = 2; RestartAfter = 3; TimeoutMilliseconds = 1000 }
        $settings | ConvertTo-Json -Depth 5 | Set-Content $file
        & docker pause $container | Out-Null   # the process freezes, like a game that hangs
        (Invoke-GameServerMonitor -WarningAction SilentlyContinue | Where-Object Name -eq $name).Status | Should -Be 'Healthy'   # first miss: grace
        (Invoke-GameServerMonitor -WarningAction SilentlyContinue | Where-Object Name -eq $name).Status | Should -Be 'Unresponsive'
        (Test-GameServerHealth -Name $name).Healthy | Should -BeFalse
        $third = Invoke-GameServerMonitor -WarningAction SilentlyContinue | Where-Object Name -eq $name
        $third.Action | Should -Be 'Restart'
        & docker inspect -f '{{.State.Paused}}' $container | Should -Be 'false'
        Wait-Healthy | Should -BeTrue
        (Test-GameServerQuery -Name $name).Responding | Should -BeTrue
        (Get-GameServer -Name $name).Status | Should -Be 'Recovered'
    }

    It 'shows a Server Code and the address with the port in the join info' {
        $j = Get-GameServerJoinInfo -Name $name
        $j.ServerCode | Should -Match '^\d{10,}$'
        $j.Addresses -join ' ' | Should -BeLike "*:$gamePort*"
    }

    It 'reads the item and vehicle lists from the game files' {
        $items = @(Get-GameServerCatalog -Name $name -Catalog item)
        $items.Count | Should -BeGreaterThan 500
        ($items | Where-Object Id -eq 15).Name | Should -Not -BeNullOrEmpty   # every Unturned item has a numeric id
        @(Get-GameServerCatalog -Name $name -Catalog vehicle).Count | Should -BeGreaterThan 20
    }

    It 'has the cheat actions available because cheats are on' {
        (Get-GameServerAction -Name $name | Where-Object Id -eq 'give').Available | Should -BeTrue
    }

    It 'runs actions through the console and shows the server''s answer' {
        Invoke-GameServerAction -Name $name -Action players | Should -Not -BeNullOrEmpty
        Invoke-GameServerAction -Name $name -Action day | Should -Not -BeNullOrEmpty
        { Invoke-GameServerAction -Name $name -Action say -Values @{ text = 'Hallo/stop' } } | Should -Throw '*/*'
    }

    It 'saves first, then backs up the world' {
        $b = Backup-GameServer -Name $name
        $b.SizeMB | Should -BeGreaterThan 0
        & docker logs --since 2m $container 2>&1 | Select-String 'Successfully saved the game' | Should -Not -BeNullOrEmpty
        $files = & docker run --rm -v 'gsm-backups:/b:ro' alpine:3.20 tar tzf "/b/$name/$($b.Name)"
        $files | Should -Contain 'Servers/Default/Server/Commands.dat'
        @($files | Where-Object { $_ -like 'Servers/Default/Level/*.dat' }).Count | Should -BeGreaterThan 0   # the world itself
    }

    It 'checks the installed Steam build against the newest one' {
        $r = Test-GameServerUpdate -Name $name
        $r.InstalledBuild | Should -Match '^\d+$'
        $r.LatestBuild | Should -Be $r.InstalledBuild
        $r.UpdateAvailable | Should -BeFalse
    }
    It 'updates a running server with a stale Steam manifest: restarts it and installs the newest build' {
        $latest = (Test-GameServerUpdate -Name $name).LatestBuild
        # The situation from a real server: the manifest names an older build than the newest.
        & docker exec -u steam $container sed -i -E 's/("buildid"[[:space:]]+")[0-9]+/\1100/' /serverdata/serverfiles/steamapps/appmanifest_1110390.acf
        (Test-GameServerUpdate -Name $name -WarningAction SilentlyContinue).GameUpdate | Should -BeTrue
        $r = Update-GameServer -Name $name -Confirm:$false
        $r.OldBuild | Should -Be '100'
        $r.NewBuild | Should -Be $latest
        $r.Message | Should -BeLike "*build 100 -> $latest*"
        (Test-GameServerHealth -Name $name).Healthy | Should -BeTrue
        (Get-GameServer -Name $name).UpdateAvailable | Should -BeFalse
    }

    It 'stops cleanly with the shutdown command (exit code 0, not killed)' {
        Stop-GameServer -Name $name
        $s = Get-GameServer -Name $name
        $s.Status | Should -Be 'Stopped'
        $s.ExitCode | Should -Be 0
    }

    It 'turns cheats off while stopped (the line is removed)' {
        Set-GameServerCheatMode -Name $name -Enabled $false
        (Get-GameServerAction -Name $name | Where-Object Id -eq 'give').Available | Should -BeFalse
        $dat = & docker run --rm -v "gsm-$name-data:/d:ro" alpine:3.20 cat /d/Servers/Default/Server/Commands.dat
        $dat | Should -Not -Contain 'Cheats'
        $dat | Should -Contain 'Password Test-Wachtwoord1'
    }

    It 'removes container and data' {
        Remove-GameServer -Name $name -RemoveBackups -Confirm:$false
        & docker ps -a -q --filter "name=^$container$" | Should -BeNullOrEmpty
        & docker volume ls -q --filter "name=^gsm-$name-data$" | Should -BeNullOrEmpty
    }
}
