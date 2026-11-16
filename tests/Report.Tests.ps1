BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:day = [datetime]'2026-11-15'
    InModuleScope GameServerManager -Parameters @{ D = $script:day } {
        # 10 samples for mc: 8 healthy, 1 crashed, 1 starting -> 80% uptime; 3 stopped samples don't count
        $statuses = @('Healthy') * 8 + 'Crashed' + 'Starting' + @('Stopped') * 3
        $t = $D.AddHours(1)
        foreach ($st in $statuses) { Write-GsmStatusSample -HostName 'local' -Server 'mc' -Status $st -Now $t; $t = $t.AddMinutes(1) }
        $log = Join-Path (Get-GsmLogFolder -HostName 'local') ('gsm-{0:yyyy-MM-dd}.jsonl' -f $D)
        @(
            @{ timestamp = $D.AddHours(2).ToString('o'); level = 'WARNING'; server = 'mc'; action = 'Monitor'; result = 'Restarting'; message = 'crash 1' }
            @{ timestamp = $D.AddHours(3).ToString('o'); level = 'INFO'; server = 'mc'; action = 'Backup'; result = 'Success'; message = 'ok' }
            @{ timestamp = $D.AddHours(4).ToString('o'); level = 'ERROR'; server = '<b>evil</b>'; action = 'Backup'; result = 'Failed'; message = 'disk <full>' }
        ) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content $log
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Report data' {
    BeforeAll { $script:data = InModuleScope GameServerManager -Parameters @{ D = $script:day } { Get-GsmReportData -HostName 'local' -Date $D } }

    It 'computes uptime only over the time the server should run' {
        ($data.Servers | Where-Object Server -eq 'mc').UptimePercent | Should -Be 80
    }
    It 'counts crashes, restarts and backups' {
        $mc = $data.Servers | Where-Object Server -eq 'mc'
        $mc.Crashes | Should -Be 1
        $mc.Restarts | Should -Be 1
        $mc.BackupsOk | Should -Be 1
        ($data.Servers | Where-Object Server -eq '<b>evil</b>').BackupsFailed | Should -Be 1
    }
    It 'lists the errors of the day' {
        $data.Errors.Count | Should -Be 1
    }
}

Describe 'New-GsmReport' {
    It 'writes an HTML file per host with escaped content and red errors' {
        $file = New-GsmReport -HostName 'local' -Date $day
        $file.FullName | Should -BeLike '*reports*local*report-2026-11-15.html'
        $html = Get-Content $file.FullName -Raw
        $html | Should -Match '80%'
        $html | Should -Match '&lt;b&gt;evil&lt;/b&gt;'
        $html | Should -Not -Match '<b>evil</b>'
        $html | Should -Match 'class="errors"'
        $html | Should -Match 'disk &lt;full&gt;'
    }
    It 'is listed by Get-GsmReport' {
        (Get-GsmReport -HostName 'local' | Select-Object -First 1).Date | Should -Be $day
    }
    It 'handles a day without data' {
        $html = Get-Content (New-GsmReport -HostName 'local' -Date $day.AddDays(-10)).FullName -Raw
        $html | Should -Match 'Geen servers met activiteit'
    }
}
