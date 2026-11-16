BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Initialize-GsmConfig' {
    It 'creates the config folder, settings and a local host on first use' {
        $root = Initialize-GsmConfig
        $root | Should -Be $env:GSM_HOME
        Join-Path $root 'settings.json' | Should -Exist
        Join-Path $root 'hosts.csv' | Should -Exist
        Join-Path $root 'servers' | Should -Exist
        (Get-GsmHost).Name | Should -Be 'local'
    }

    It 'does not overwrite existing settings' {
        $file = Join-Path $env:GSM_HOME 'settings.json'
        '{ "LogLevel": "DEBUG" }' | Set-Content $file
        Initialize-GsmConfig | Out-Null
        (Get-GsmSetting).LogLevel | Should -Be 'DEBUG'
    }
}

Describe 'Get-GsmSetting' {
    It 'returns a single hashtable with defaults for missing keys' {
        '{ "LogLevel": "WARNING", "Restart": { "MaxAttempts": 5 } }' | Set-Content (Join-Path $env:GSM_HOME 'settings.json')
        $s = Get-GsmSetting
        $s | Should -BeOfType [hashtable]
        $s.LogLevel | Should -Be 'WARNING'
        $s.Restart.MaxAttempts | Should -Be 5
        $s.Restart.WindowMinutes | Should -Be 30
        $s.Web.Port | Should -Be 8080
    }

    It 'gives a clear error for a broken settings file' {
        '{ not json' | Set-Content (Join-Path $env:GSM_HOME 'settings.json')
        { Get-GsmSetting } | Should -Throw '*ongeldig*'
        '{}' | Set-Content (Join-Path $env:GSM_HOME 'settings.json')
    }
}

Describe 'Logging' {
    BeforeEach { '{}' | Set-Content (Join-Path $env:GSM_HOME 'settings.json') }

    It 'writes JSON lines with user, host, server, action and result' {
        Set-GsmAuditUser -UserName 'kainy'
        InModuleScope GameServerManager { Write-GsmLog -Message 'test' -HostName 'h1' -Server 's1' -Action 'Test' -Result 'Success' }
        $entry = Get-GsmLog -Server 's1' | Select-Object -First 1
        $entry.user | Should -Be 'kainy'
        $entry.host | Should -Be 'h1'
        $entry.action | Should -Be 'Test'
        $entry.level | Should -Be 'INFO'
        Set-GsmAuditUser -UserName ''
    }

    It 'skips messages below the configured level' {
        '{ "LogLevel": "WARNING" }' | Set-Content (Join-Path $env:GSM_HOME 'settings.json')
        InModuleScope GameServerManager { Write-GsmLog -Message 'hidden' -Server 'quiet' }
        Get-GsmLog -Server 'quiet' | Should -BeNullOrEmpty
    }

    It 'filters by minimum level' {
        InModuleScope GameServerManager {
            Write-GsmLog -Message 'info' -Server 'lv'
            Write-GsmLog -Level ERROR -Message 'boom' -Server 'lv'
        }
        $entries = @(Get-GsmLog -Server 'lv' -Level ERROR)
        $entries.Count | Should -Be 1
        $entries[0].message | Should -Be 'boom'
    }

    It 'writes each host to its own log folder' {
        InModuleScope GameServerManager {
            Write-GsmLog -Message 'a' -HostName 'pc-a' -Server 'sa'
            Write-GsmLog -Message 'b' -HostName 'pc-b' -Server 'sb'
            Write-GsmLog -Message 'c' -Server 'sc'
        }
        $logs = Join-Path $env:GSM_HOME 'logs'
        Get-ChildItem (Join-Path $logs 'pc-a') -Filter 'gsm-*.jsonl' | Should -HaveCount 1
        Get-ChildItem (Join-Path $logs '_control') -Filter 'gsm-*.jsonl' | Should -HaveCount 1
        (Get-GsmLog -HostName 'pc-a').server | Should -Be @('sa')
        (Get-GsmLog).server | Should -Contain 'sb'
    }

    It 'never uses an unsafe host name as a folder' {
        InModuleScope GameServerManager { Write-GsmLog -Message 'x' -HostName '../evil' -Server 'ev' }
        Join-Path $env:GSM_HOME 'evil' | Should -Not -Exist
        (Get-GsmLog -Server 'ev').host | Should -Be '../evil'
    }

    It 'rotation removes old files in every host folder' {
        $old2 = Join-Path $env:GSM_HOME 'logs' 'pc-a' 'gsm-2000-01-01.jsonl'
        '{}' | Set-Content $old2
        (Get-Item $old2).LastWriteTime = (Get-Date).AddDays(-30)
        Invoke-GsmLogRotation
        $old2 | Should -Not -Exist
    }

    It 'rotation removes files older than the retention period' {
        $old = Join-Path $env:GSM_HOME 'logs' 'gsm-2000-01-01.jsonl'
        '{}' | Set-Content $old
        (Get-Item $old).LastWriteTime = (Get-Date).AddDays(-30)
        Invoke-GsmLogRotation
        $old | Should -Not -Exist
    }
}
