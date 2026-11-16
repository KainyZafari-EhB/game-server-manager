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
