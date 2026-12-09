# Integration test of the Factorio profile against real Docker on this machine (host 'local').
# Run with: ./Invoke-Tests.ps1 -Integration   (downloads factoriotools/factorio, ~600 MB)
BeforeDiscovery {
    $script:dockerOk = $false
    try { $null = & docker version --format '{{.Server.Version}}' 2>$null; $script:dockerOk = ($LASTEXITCODE -eq 0) } catch { }
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:name = 'it-fac-' + (Get-Random -Maximum 99999)
    $script:container = "gsm-$name"
    function Wait-Healthy { param([int]$Seconds = 300)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        do { if ((Test-GameServerHealth -Name $name).Healthy) { return $true }; Start-Sleep 3 } while ($sw.Elapsed.TotalSeconds -lt $Seconds)
        $false
    }
}

AfterAll {
    if (Get-GameServer | Where-Object Name -eq $name) { Remove-GameServer -Name $name -RemoveBackups -Confirm:$false }
    Clear-GsmTestEnvironment
}

Describe 'Factorio on real Docker' -Tag 'Integration' -Skip:(-not $dockerOk) {
    It 'installs and starts the server on a free UDP port' {
        $s = New-GameServer -Name $name -Game 'factorio' -HostName 'local'
        $s.Status | Should -Be 'Running'
        $s.Ports | Should -BeLike '*UDP*'
    }
    It 'becomes healthy (map created, game hosted)' {
        Wait-Healthy | Should -BeTrue
    }
    It 'answers console commands over RCON' {
        Send-GameServerCommand -Name $name -Command '/players online' | Should -BeLike '*Online players (0)*'
    }
    It 'runs the action buttons' {
        Invoke-GameServerAction -Name $name -Action 'say' -Values @{ text = 'Hallo vanuit de test' } | Out-Null
        Start-Sleep 1
        & docker logs $container 2>&1 | Select-String -SimpleMatch 'Hallo vanuit de test' | Should -Not -BeNullOrEmpty
        Invoke-GameServerAction -Name $name -Action 'save' | Out-Null
    }
    It 'backs up and restores the map' {
        $b = Backup-GameServer -Name $name
        $b.SizeMB | Should -BeGreaterThan 0
        & docker exec $container sh -c 'rm -f /factorio/saves/*.zip'
        Restore-GameServer -Name $name -Backup $b.Name -Confirm:$false | Out-Null
        & docker exec $container sh -c 'ls /factorio/saves/*.zip' | Should -Not -BeNullOrEmpty
        Wait-Healthy | Should -BeTrue
    }
    It 'saves the map on a normal stop and reports Stopped' {
        Stop-GameServer -Name $name | Out-Null
        (Get-GameServer -Name $name).Status | Should -Be 'Stopped'
        & docker logs $container 2>&1 | Select-String 'Saving map as' | Should -Not -BeNullOrEmpty
    }
    It 'refuses a join password (Factorio keeps it in JSON)' {
        { New-GameServer -Name "$name-pw" -Game 'factorio' -HostName 'local' -Password (ConvertTo-SecureString 'geheim' -AsPlainText -Force) } |
            Should -Throw '*geen serverwachtwoord.'
    }
    It 'removes container and data' {
        Remove-GameServer -Name $name -RemoveBackups -Confirm:$false
        & docker ps -a --format '{{.Names}}' | Should -Not -Contain $container
    }
}
