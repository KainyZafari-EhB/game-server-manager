# Discord notifications: which log entries become a message, the message itself, sending it over
# real HTTP (to a small local listener that plays Discord), and the cmdlets.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:hook = 'https://discord.com/api/webhooks/123456789012345678/abcdefghijklmnopqrstuvwxyz_ABCDEFG-123'

    # A local web server that answers like Discord's webhook endpoint and keeps what it got.
    function Start-FakeWebhook {
        param([int]$Status = 204)
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0); $l.Start(); $port = $l.LocalEndpoint.Port; $l.Stop()
        $http = [System.Net.HttpListener]::new(); $http.Prefixes.Add("http://127.0.0.1:$port/"); $http.Start()
        $job = Start-ThreadJob -ArgumentList $http, $Status -ScriptBlock {
            param($http, $status)
            $ctx = $http.GetContext()
            $body = [System.IO.StreamReader]::new($ctx.Request.InputStream).ReadToEnd()
            $ctx.Response.StatusCode = $status; $ctx.Response.Close()
            [pscustomobject]@{ Method = $ctx.Request.HttpMethod; ContentType = $ctx.Request.ContentType; Body = $body }
        }
        [pscustomobject]@{ Url = "http://127.0.0.1:$port/api/webhooks/1/x"; Http = $http; Job = $job }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Get-GsmNotificationEvent' {
    It 'turns a crash restart into a message' {
        $e = InModuleScope GameServerManager { Get-GsmNotificationEvent -Entry ([pscustomobject]@{ action = 'Monitor'; result = 'Restarting' }) }
        $e.Title | Should -BeLike '*herstart*'
        $e.Key | Should -Be 'Monitor/Restarting'
    }
    It 'ignores ordinary entries and events that are turned off' {
        InModuleScope GameServerManager { Get-GsmNotificationEvent -Entry ([pscustomobject]@{ action = 'StartServer'; result = 'Success' }) } | Should -BeNullOrEmpty
        InModuleScope GameServerManager { Get-GsmNotificationEvent -Entry ([pscustomobject]@{ action = 'Backup'; result = 'Failed' }) -Enabled 'Monitor/GaveUp' } | Should -BeNullOrEmpty
    }
}

Describe 'New-GsmDiscordPayload' {
    It 'makes one embed with title, message, server, host and time' {
        $raw = InModuleScope GameServerManager { New-GsmDiscordPayload -Title 'T' -Message 'M' -Color 255 -Server 'mc' -HostName 'local' -Time ([datetime]'2026-12-09T10:00:00Z') }
        $raw | Should -BeLike '*"timestamp":"2026-12-09T10:00:00.000Z"*'
        $p = $raw | ConvertFrom-Json
        $p.embeds[0].title | Should -Be 'T'
        $p.embeds[0].color | Should -Be 255
        $p.embeds[0].fields.value | Should -Be @('mc', 'local')
    }
    It 'never pings anyone, even when the log text says @everyone' {
        $p = InModuleScope GameServerManager { New-GsmDiscordPayload -Title 'T' -Message '@everyone kijk' } | ConvertFrom-Json
        @($p.allowed_mentions.parse).Count | Should -Be 0
    }
    It 'cuts text that is longer than Discord allows' {
        $p = InModuleScope GameServerManager { New-GsmDiscordPayload -Title ('x' * 300) -Message ('y' * 5000) } | ConvertFrom-Json
        $p.embeds[0].title.Length | Should -Be 256
        $p.embeds[0].description.Length | Should -Be 4000
    }
}

Describe 'Send-GsmDiscordMessage over real HTTP' {
    It 'posts the JSON to the webhook' {
        $fake = Start-FakeWebhook
        try {
            InModuleScope GameServerManager -Parameters @{ U = $fake.Url } { Send-GsmDiscordMessage -Url $U -Payload '{"content":"héllo"}' }
            $got = $fake.Job | Wait-Job -Timeout 10 | Receive-Job
            $got.Method | Should -Be 'POST'
            $got.ContentType | Should -BeLike 'application/json*'
            ($got.Body | ConvertFrom-Json).content | Should -Be 'héllo'
        }
        finally { $fake.Http.Stop(); $fake.Job | Remove-Job -Force }
    }
    It 'explains a removed webhook (404)' {
        $fake = Start-FakeWebhook -Status 404
        try { { InModuleScope GameServerManager -Parameters @{ U = $fake.Url } { Send-GsmDiscordMessage -Url $U -Payload '{}' } } | Should -Throw '*bestaat niet meer*' }
        finally { $fake.Http.Stop(); $fake.Job | Remove-Job -Force }
    }
}

Describe 'Set-GsmNotification and Get-GsmNotification' {
    It 'is off at first' {
        (Get-GsmNotification).Enabled | Should -BeFalse
    }
    It 'refuses something that is not a Discord webhook' {
        { Set-GsmNotification -DiscordWebhookUrl 'https://example.com/api/webhooks/1/abc' } | Should -Throw '*Ongeldige Discord-webhook*'
        (Get-GsmNotification).Enabled | Should -BeFalse
    }
    It 'stores the webhook and shows it without the secret part' {
        $n = Set-GsmNotification -DiscordWebhookUrl $hook
        $n.Enabled | Should -BeTrue
        $n.Webhook | Should -Be 'https://discord.com/api/webhooks/123456789012345678/abcd...'
        (Get-Content (Join-Path $env:GSM_HOME 'settings.json') -Raw) | Should -BeLike "*$hook*"
    }
    It 'chooses the events and refuses unknown ones' {
        (Set-GsmNotification -Events 'Monitor/GaveUp', 'Backup/Failed').Events | Where-Object Enabled | ForEach-Object Event | Should -Be @('Monitor/GaveUp', 'Backup/Failed')
        { Set-GsmNotification -Events 'Iets/Anders' } | Should -Throw '*Onbekende gebeurtenis*'
    }
    It 'turns off with -Disable' {
        (Set-GsmNotification -Disable).Enabled | Should -BeFalse
    }
}

Describe 'Invoke-GsmNotification from Write-GsmLog' {
    BeforeAll { Set-GsmNotification -DiscordWebhookUrl $hook -Events 'Monitor/Restarting', 'Monitor/Recovered' | Out-Null }
    AfterAll { Set-GsmNotification -Disable | Out-Null }
    BeforeEach {
        $script:posts = [System.Collections.Generic.List[object]]::new()
        Mock Send-GsmDiscordMessage -ModuleName GameServerManager -MockWith { $script:posts.Add(($Payload | ConvertFrom-Json)) }
    }
    It 'sends a message when the monitor restarts a server' {
        InModuleScope GameServerManager { Write-GsmLog -Level WARNING -Message "Server 'mc': Gecrasht (exit code 137)" -HostName 'local' -Server 'mc' -Action 'Monitor' -Result 'Restarting' -WarningAction SilentlyContinue }
        $posts.Count | Should -Be 1
        $posts[0].embeds[0].description | Should -BeLike '*exit code 137*'
    }
    It 'sends nothing for ordinary log lines' {
        InModuleScope GameServerManager { Write-GsmLog -Message 'gestart' -Server 'mc' -Action 'StartServer' -Result 'Success' }
        $posts.Count | Should -Be 0
    }
    It 'also sends events below the log level (only the file skips them)' {
        $file = Join-Path $env:GSM_HOME 'settings.json'
        $s = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable; $s.LogLevel = 'WARNING'; $s | ConvertTo-Json -Depth 6 | Set-Content $file
        try {
            InModuleScope GameServerManager { Write-GsmLog -Message 'weer klaar' -Server 'mc' -Action 'Monitor' -Result 'Recovered' }
            $posts.Count | Should -Be 1
            Get-GsmLog -Server 'mc' | Where-Object message -eq 'weer klaar' | Should -BeNullOrEmpty
        }
        finally { $s.LogLevel = 'INFO'; $s | ConvertTo-Json -Depth 6 | Set-Content $file }
    }
    It 'logs a failed message as a warning and does not break the action' {
        Mock Send-GsmDiscordMessage -ModuleName GameServerManager -MockWith { throw 'Discord-melding niet verstuurd: test' }
        { InModuleScope GameServerManager { Write-GsmLog -Level WARNING -Message 'crash' -Server 'mc' -Action 'Monitor' -Result 'Restarting' -WarningAction SilentlyContinue } } | Should -Not -Throw
        (Get-GsmLog -Server 'mc' | Where-Object action -eq 'Notify' | Select-Object -First 1).result | Should -Be 'Failed'
    }
}

Describe 'Send-GsmTestNotification' {
    It 'asks for a webhook first' {
        { Send-GsmTestNotification } | Should -Throw '*nog geen Discord-webhook*'
    }
    It 'sends a test message and logs it' {
        Set-GsmNotification -DiscordWebhookUrl $hook | Out-Null
        Mock Send-GsmDiscordMessage -ModuleName GameServerManager -MockWith { }
        Send-GsmTestNotification
        Should -Invoke Send-GsmDiscordMessage -ModuleName GameServerManager -Times 1 -ParameterFilter { $Url -eq $hook -and $Payload -like '*Testbericht*' }
        (Get-GsmLog | Where-Object action -eq 'Notify' | Select-Object -First 1).result | Should -Be 'Success'
        Set-GsmNotification -Disable | Out-Null
    }
}

Describe 'Save-GsmSetting' {
    It 'writes the settings so the next read sees them' {
        InModuleScope GameServerManager { $s = Get-GsmSetting; $s.PortSearchRange = 77; Save-GsmSetting -Settings $s }
        (Get-GsmSetting).PortSearchRange | Should -Be 77
    }
}
