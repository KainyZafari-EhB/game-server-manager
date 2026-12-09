# CPU/RAM measurements: reading docker stats, storing and reading samples, the cmdlet, the
# monitor round that measures, and the charts on the server page.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    # A Minecraft server that becomes ready gets its item list made in the container: not in unit tests.
    Mock Get-GameServerCatalog -ModuleName GameServerManager -MockWith { }
    InModuleScope GameServerManager {
        Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; DesiredState = 'Running'; Ports = @() })
    }
    $script:line = '{"BlockIO":"0B / 2.05MB","CPUPerc":"117.37%","MemPerc":"2.28%","MemUsage":"728.4MiB / 31.2GiB","Name":"gsm-mc","PIDs":"71"}'
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'ConvertFrom-GsmByteSize' {
    It 'reads <Text>' -TestCases @(
        @{ Text = '728.4MiB'; Bytes = 728.4 * 1MB }
        @{ Text = '31.2GiB'; Bytes = 31.2 * 1GB }
        @{ Text = '1.5GB'; Bytes = 1.5e9 }
        @{ Text = ' 0B '; Bytes = 0 }
        @{ Text = '512kB'; Bytes = 512000 }
    ) {
        InModuleScope GameServerManager -Parameters @{ T = $Text } { ConvertFrom-GsmByteSize $T } | Should -Be $Bytes
    }
    It 'returns nothing for text that is not a size' {
        InModuleScope GameServerManager { ConvertFrom-GsmByteSize '--' } | Should -BeNullOrEmpty
    }
}

Describe 'ConvertFrom-GsmDockerStat' {
    It 'reads CPU (above 100 % = more than one core) and memory in MB' {
        $s = InModuleScope GameServerManager -Parameters @{ L = $line } { ConvertFrom-GsmDockerStat -Line $L }
        $s.Container | Should -Be 'gsm-mc'
        $s.CpuPercent | Should -Be 117.4
        $s.MemoryMB | Should -Be 728.4
        $s.MemoryLimitMB | Should -Be 31949
    }
    It 'skips lines it cannot read (a stopped container shows "--")' {
        InModuleScope GameServerManager { ConvertFrom-GsmDockerStat -Line '{"Name":"x","CPUPerc":"--","MemUsage":"-- / --"}' } | Should -BeNullOrEmpty
        InModuleScope GameServerManager { ConvertFrom-GsmDockerStat -Line 'Error: no such container' } | Should -BeNullOrEmpty
    }
}

Describe 'Write-GsmStatsSample and Read-GsmStatsSample' {
    It 'keeps samples per host and day and reads back only the asked server and period' {
        InModuleScope GameServerManager {
            $st = [pscustomobject]@{ CpuPercent = 10; MemoryMB = 500; MemoryLimitMB = 4096 }
            Write-GsmStatsSample -HostName 'local' -Server 'mc' -Stat $st -Now ([datetime]'2026-12-08 23:50')
            Write-GsmStatsSample -HostName 'local' -Server 'mc' -Stat $st -Now ([datetime]'2026-12-09 00:10')
            Write-GsmStatsSample -HostName 'local' -Server 'other' -Stat $st -Now ([datetime]'2026-12-09 00:11')
        }
        Test-Path (Join-Path $env:GSM_HOME 'logs' 'local' 'stats-2026-12-09.jsonl') | Should -BeTrue
        $r = @(InModuleScope GameServerManager { Read-GsmStatsSample -HostName 'local' -Server 'mc' -Since ([datetime]'2026-12-08 23:00') })
        $r.Count | Should -Be 2
        $r[0].Time | Should -BeLessThan $r[1].Time
        @(InModuleScope GameServerManager { Read-GsmStatsSample -HostName 'local' -Server 'mc' -Since ([datetime]'2026-12-09 00:00') }).Count | Should -Be 1
    }
    It 'is rotated with the logs' {
        $old = Join-Path $env:GSM_HOME 'logs' 'local' 'stats-2020-01-01.jsonl'
        Set-Content $old '{}'; (Get-Item $old).LastWriteTime = [datetime]'2020-01-01'
        Invoke-GsmLogRotation
        Test-Path $old | Should -BeFalse
    }
}

Describe 'Get-GameServerUsage' {
    It 'reads the history of the last hours' {
        InModuleScope GameServerManager { Write-GsmStatsSample -HostName 'local' -Server 'mc' -Stat ([pscustomobject]@{ CpuPercent = 42; MemoryMB = 900; MemoryLimitMB = $null }) }
        $r = @(Get-GameServerUsage -Name 'mc' -Hours 1)
        $r.Count | Should -Be 1
        $r[0].CpuPercent | Should -Be 42
    }
    It 'measures right now with -Now' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { $script:line }
        (Get-GameServerUsage -Name 'mc' -Now).MemoryMB | Should -Be 728.4
        Should -Invoke Invoke-GsmOnSingleHost -ModuleName GameServerManager -ParameterFilter { $ArgumentList[0] -contains 'gsm-mc' }
    }
    It 'says so when there is nothing to measure' {
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith { }
        { Get-GameServerUsage -Name 'mc' -Now } | Should -Throw '*draait de server*'
        { Get-GameServerUsage -Name 'nope' } | Should -Throw '*Onbekende server*'
    }
}

Describe 'Invoke-GameServerMonitor measures running servers' {
    It 'asks docker stats once per host and stores a sample per server' {
        Remove-Item (Join-Path $env:GSM_HOME 'logs' 'local' 'stats-*.jsonl') -ErrorAction SilentlyContinue
        $script:kinds = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            $script:kinds.Add($kind)
            $out = switch ($kind) {
                'MonitorState' { [pscustomobject]@{ Container = 'gsm-mc'; Exists = $true; Running = $true; Ready = $true; ExitCode = 0; StartedAt = 's1'; UptimeSeconds = 50 } }
                'ContainerStats' { $script:line }
            }
            [pscustomobject]@{ Host = 'local'; Success = $true; Output = $out; Error = $null }
        }
        Invoke-GameServerMonitor | Out-Null
        @($script:kinds | Where-Object { $_ -eq 'ContainerStats' }).Count | Should -Be 1
        (Get-GameServerUsage -Name 'mc' -Hours 1)[-1].CpuPercent | Should -Be 117.4
    }
}

Describe 'HostScript.ContainerStats on real Docker' -Tag 'Integration' {
    BeforeDiscovery {
        $script:dockerOk = $false
        try { $null = & docker version --format '{{.Server.Version}}' 2>$null; $script:dockerOk = ($LASTEXITCODE -eq 0) } catch { }
    }
    It 'measures a running container' -Skip:(-not $dockerOk) {
        $c = 'gsm-it-stats-' + (Get-Random -Maximum 99999)
        & docker run -d --name $c alpine:3.20 sleep 60 | Out-Null
        try {
            $lines = @(& $HS.ContainerStats ([string[]]@($c)))
            $s = InModuleScope GameServerManager -Parameters @{ L = $lines[0] } { ConvertFrom-GsmDockerStat -Line $L }
            $s.Container | Should -Be $c
            $s.MemoryMB | Should -BeGreaterThan 0
            $s.MemoryLimitMB | Should -BeGreaterThan 100
        }
        finally { & docker rm -f $c | Out-Null }
    }
}
