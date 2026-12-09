# Integration test of the web interface: starts the real web server (Pode) as a separate process
# with its own temporary config, and uses it over HTTP the way a browser does: log in, create a
# Minecraft server with the form, use it, and remove it again. Needs Docker and Pode.
# Run with: ./Invoke-Tests.ps1 -Integration
BeforeDiscovery {
    $script:canRun = $false
    try {
        $null = & docker version --format '{{.Server.Version}}' 2>$null
        $script:canRun = ($LASTEXITCODE -eq 0) -and [bool](Get-Module Pode -ListAvailable)
    }
    catch { }
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:name = 'it-web-' + (Get-Random -Maximum 99999)
    $script:user = 'webtest'
    $script:pass = 'Integratie-Test-' + (Get-Random -Maximum 99999)
    Set-GsmWebUser -UserName $user -Password (ConvertTo-SecureString $pass -AsPlainText -Force)

    # A free port, then the web server as its own process (it inherits GSM_HOME).
    $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0); $l.Start()
    $script:port = $l.LocalEndpoint.Port; $l.Stop()
    $script:base = "http://127.0.0.1:$port"
    $script:webLog = Join-Path $env:GSM_HOME 'web-out.txt'
    # The path is quoted: Start-Process joins the arguments with spaces, and the repo path may contain spaces.
    $webScript = (Resolve-Path (Join-Path $PSScriptRoot '..' '..' 'web' 'Start-GsmWeb.ps1')).Path
    $script:web = Start-Process -FilePath (Get-Process -Id $PID).Path -PassThru `
        -ArgumentList '-NoProfile', '-File', "`"$webScript`"", '-Address', '127.0.0.1', '-Port', $port `
        -RedirectStandardOutput $webLog -RedirectStandardError "$webLog.err"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Milliseconds 500
        $up = try { (Invoke-WebRequest "$base/login" -TimeoutSec 2).StatusCode -eq 200 } catch { $false }
    } until ($up -or $web.HasExited -or $sw.Elapsed.TotalSeconds -gt 60)
    if (-not $up) { throw "Webinterface start niet: $(Get-Content $webLog, "$webLog.err" -Raw -ErrorAction SilentlyContinue)" }

    function Get-Csrf { param([string]$Html) [regex]::Match($Html, 'name="pode.csrf" value="([^"]+)"').Groups[1].Value }
    function Get-Flash {
        param([string]$Html)
        foreach ($m in [regex]::Matches($Html, '<div class="flash (\w+)">([^<]*)</div>')) {
            [pscustomobject]@{ Kind = $m.Groups[1].Value; Text = [System.Net.WebUtility]::HtmlDecode($m.Groups[2].Value) }
        }
    }
    function Get-Page { param([string]$Path, $Session = $script:session) Invoke-WebRequest "$base$Path" -WebSession $Session }
    # Posts a form like the browser: takes a fresh CSRF token from the page the form is on.
    function Send-Form {
        param([string]$Path, [hashtable]$Body = @{}, [string]$From = "/servers/$name")
        $Body['pode.csrf'] = Get-Csrf (Get-Page $From).Content
        # Encoded like a browser does: a field with several values (checkboxes) is sent once per value.
        $pairs = foreach ($k in $Body.Keys) { foreach ($v in @($Body[$k])) { [uri]::EscapeDataString($k) + '=' + [uri]::EscapeDataString("$v") } }
        Invoke-WebRequest "$base$Path" -WebSession $script:session -Method Post -Body ($pairs -join '&') -ContentType 'application/x-www-form-urlencoded' -Headers @{ Referer = "$base$From" }
    }
    function Get-FinalPath { param($Response) $Response.BaseResponse.RequestMessage.RequestUri.AbsolutePath }
    function Wait-Healthy { param([int]$Seconds = 300)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        do { if ((Test-GameServerHealth -Name $name).Healthy) { return $true }; Start-Sleep 3 } while ($sw.Elapsed.TotalSeconds -lt $Seconds)
        $false
    }
}

AfterAll {
    if ($web -and -not $web.HasExited) { $web.Kill($true); $web.WaitForExit(10000) | Out-Null }
    if (Get-GameServer | Where-Object Name -eq $name) { Remove-GameServer -Name $name -RemoveBackups -Confirm:$false }
    Clear-GsmTestEnvironment
}

Describe 'Web interface over HTTP' -Tag 'Integration' -Skip:(-not $canRun) {
    Context 'Logging in' {
        It 'sends a visitor who is not logged in to the login page' {
            $r = Invoke-WebRequest "$base/"
            Get-FinalPath $r | Should -Be '/login'
            $r.Content | Should -BeLike '*name="password"*'
        }
        It 'refuses a wrong password' {
            $r = Invoke-WebRequest "$base/login" -SessionVariable bad
            $r = Invoke-WebRequest "$base/login" -WebSession $bad -Method Post -Body @{ username = $user; password = 'fout-wachtwoord'; 'pode.csrf' = (Get-Csrf $r.Content) }
            Get-FinalPath $r | Should -Be '/login'
            Get-FinalPath (Get-Page '/' $bad) | Should -Be '/login'
        }
        It 'refuses a login without CSRF token' {
            { Invoke-WebRequest "$base/login" -Method Post -Body @{ username = $user; password = $pass } } | Should -Throw '*403*'
        }
        It 'logs in with the right password' {
            $r = Invoke-WebRequest "$base/login" -SessionVariable s
            $r = Invoke-WebRequest "$base/login" -WebSession $s -Method Post -Body @{ username = $user; password = $pass; 'pode.csrf' = (Get-Csrf $r.Content) }
            Get-FinalPath $r | Should -Be '/'
            $r.Content | Should -BeLike "*$user*Afmelden*"
            $script:session = $s
        }
    }

    Context 'Every page opens' {
        It '<_> answers 200 with the menu' -TestCases @('/', '/servers', '/servers/new', '/help/gsm', '/hosts', '/logs', '/reports', '/notifications', '/help/gslt', '/help/internet/minecraft-java', '/help/internet/unturned') {
            $r = Get-Page $_
            $r.StatusCode | Should -Be 200
            Get-FinalPath $r | Should -Be $_
            $r.Content | Should -BeLike '*<nav>*'
        }
        It 'shows the internet guides from docs/, with their tables, and nothing for other names' {
            $p = (Get-Page '/help/internet/minecraft-java').Content
            $p | Should -BeLike '*<h1>Minecraft: vrienden laten meedoen via internet</h1>*'
            $p | Should -BeLike '*<table>*playit.gg*Tailscale*'
            $p | Should -BeLike '*target="_blank" rel="noopener"*'
            $p | Should -Not -Match '\{(poort|ip|adres|protocol)\}'
            (Get-Page '/help/internet/unturned').Content | Should -BeLike '*Server Code*304930*'
            foreach ($bad in '/help/internet/bestaat-niet', '/help/internet/..%2F..%2FREADME', '/servers/bestaat-niet/online') {
                { Get-Page $bad } | Should -Throw '*404*'
            }
        }
        It 'refuses a form post without CSRF token' {
            { Invoke-WebRequest "$base/servers" -WebSession $session -Method Post -Body @{ name = 'x'; game = 'minecraft-java'; host = 'local' } } | Should -Throw '*403*'
        }
        It 'shows a refused name as a red message, encoded' {
            $r = Send-Form '/servers' @{ name = '<b>x'; game = 'minecraft-java'; host = 'local' } -From '/servers/new'
            Get-FinalPath $r | Should -Be '/servers/new'
            (Get-Flash $r.Content).Kind | Should -Contain 'error'
            $r.Content | Should -Not -BeLike '*<b>x*'
            Get-GameServer | Where-Object Name -eq '<b>x' | Should -BeNullOrEmpty
        }
    }

    Context 'Discord notifications' {
        It 'stores the webhook and the chosen events from the form' {
            $hook = 'https://discord.com/api/webhooks/123456789012345678/abcdefghijklmnopqrstuvwxyz_ABCDEFG-123'
            $r = Send-Form '/notifications' @{ webhook = $hook; ev = @('Monitor/GaveUp', 'Backup/Failed') } -From '/notifications'
            (Get-Flash $r.Content).Text | Should -Contain 'Meldingen opgeslagen.'
            $r.Content | Should -BeLike '*webhooks/123456789012345678/abcd...*'
            $r.Content | Should -Not -BeLike "*$hook*"
            $n = Get-GsmNotification
            ($n.Events | Where-Object Enabled).Event | Should -Be @('Monitor/GaveUp', 'Backup/Failed')
        }
        It 'refuses an URL that is not a Discord webhook' {
            $r = Send-Form '/notifications' @{ webhook = 'https://example.com/x' } -From '/notifications'
            (Get-Flash $r.Content).Kind | Should -Contain 'error'
        }
        It 'turns them off' {
            (Get-Flash (Send-Form '/notifications/disable' -From '/notifications').Content).Text | Should -Contain 'Discord-meldingen staan uit.'
            (Get-GsmNotification).Enabled | Should -BeFalse
        }
    }

    Context 'A Minecraft server from start to end' {
        It 'creates and starts it with the new-server form' {
            $r = Send-Form '/servers' @{ name = $name; game = 'minecraft-java'; host = 'local'; autosave = '0'; backupInterval = '0'; retention = '3' } -From '/servers/new'
            Get-FinalPath $r | Should -Be "/servers/$name"
            (Get-Flash $r.Content | Where-Object Kind -eq 'error').Text | Should -BeNullOrEmpty
            (Get-Flash $r.Content).Text | Should -Contain "Server '$name' is aangemaakt en gestart."
            (Get-GameServer -Name $name).Status | Should -Be 'Running'
        }
        It 'becomes ready, and the page says so and shows how to join' {
            Wait-Healthy | Should -BeTrue
            $p = (Get-Page "/servers/$name").Content
            $p | Should -BeLike '*De server is klaar*'
            $p | Should -BeLike '*<h2>Verbinden</h2>*'
            $p | Should -BeLike '*<h2>Wie mag erop?</h2>*'
            $p | Should -BeLike "*Via internet*href=`"/servers/$name/online`"*"
            $p | Should -Not -BeLike '*Over het internet:*'
        }
        It 'shows the internet guide with this server''s own port and address filled in' {
            $port = ((Get-GameServer -Name $name).Ports -split '/')[1]
            $p = (Get-Page "/servers/$name/online").Content
            $p | Should -BeLike "*De gegevens van server <b>$name</b>*"
            $p | Should -BeLike "*data-label=`"Wat je invult`"><code>$port</code>*"
            $p | Should -BeLike '*data-label="Wat je invult"><strong>TCP</strong>*'
            $p | Should -Not -Match '\{(poort|ip|adres|protocol|serverpagina)\}'
        }
        It 'sends a console command and shows the answer' {
            $r = Send-Form "/servers/$name/console" @{ command = 'list' }
            $r.Content | Should -BeLike '*<pre class="console">&gt; list*players online*'
        }
        It 'shows the live output of the server, and then only newer lines' {
            $p = (Get-Page "/servers/$name").Content
            $p | Should -BeLike "*id=`"liveOutput`" data-src=`"/servers/$name/output`"*"
            $out = Invoke-RestMethod "$base/servers/$name/output" -WebSession $session
            $out.lines.text -join "`n" | Should -Match 'Done \(\d'
            $out.after | Should -Not -BeNullOrEmpty
            Send-GameServerCommand -Name $name -Command 'say live-test' | Out-Null
            Start-Sleep -Seconds 1
            $next = Invoke-RestMethod "$base/servers/$name/output?after=$([uri]::EscapeDataString($out.after))" -WebSession $session
            $next.lines.text -join "`n" | Should -BeLike '*live-test*'
            $next.lines.text -join "`n" | Should -Not -Match 'Done \(\d'
        }
        It 'measures CPU and memory and shows them as charts' {
            Invoke-GameServerMonitor | Out-Null
            Start-Sleep -Seconds 2
            Invoke-GameServerMonitor | Out-Null
            @(Get-GameServerUsage -Name $name -Hours 1).Count | Should -BeGreaterOrEqual 2
            $p = (Get-Page "/servers/$name").Content
            $p | Should -BeLike '*<section id="gebruik">*id="chart-cpu"*<svg*data-points=*id="chart-mem"*<svg*'
            (Get-Page "/servers/$name`?hours=1").Content | Should -BeLike '*hours=1#gebruik" class="active"*'
        }
        It 'answers with an error for an invalid stamp, not with a page' {
            $r = Invoke-WebRequest "$base/servers/$name/output?after=gisteren" -WebSession $session -SkipHttpErrorCheck
            $r.StatusCode | Should -Be 400
            ($r.Content | ConvertFrom-Json).error | Should -BeLike '*Ongeldige tijd*'
        }
        It 'puts a player on the whitelist and turns it on' {
            (Get-Flash (Send-Form "/servers/$name/whitelist" @{ op = 'add'; player = 'Notch' }).Content).Kind | Should -Be 'info'
            (Get-Flash (Send-Form "/servers/$name/whitelist" @{ op = 'on' }).Content).Kind | Should -Be 'info'
            $w = Get-GameServerWhitelist -Name $name
            $w.Enabled | Should -BeTrue
            $w.Players | Should -Contain 'Notch'
        }
        It 'saves the world' {
            (Get-Flash (Send-Form "/servers/$name/save").Content).Text | Should -Contain "Server '$name' opgeslagen."
        }
        It 'makes a back-up that shows on the page' {
            (Get-Flash (Send-Form "/servers/$name/backup").Content).Text | Should -Contain "Server '$name' geback-upt."
            @(Get-GameServerBackup -Name $name).Count | Should -Be 1
            (Get-Page "/servers/$name").Content | Should -BeLike '*Herstellen*'
        }
        It 'stops it' {
            (Get-Flash (Send-Form "/servers/$name/stop").Content).Kind | Should -Be 'info'
            (Get-GameServer -Name $name).Status | Should -Be 'Stopped'
        }
        It 'records the web user in the log for everything done' {
            $mine = @(Get-GsmLog -Server $name | Where-Object user -eq $user)
            $mine.Count | Should -BeGreaterOrEqual 5
            $mine.message -join "`n" | Should -BeLike '*Notch*'
        }
        It 'removes it with its back-ups' {
            $r = Send-Form "/servers/$name/remove" @{ removeBackups = '1' }
            Get-FinalPath $r | Should -Be '/'
            Get-GameServer | Where-Object Name -eq $name | Should -BeNullOrEmpty
            & docker ps -a -q --filter "name=^gsm-$name$" | Should -BeNullOrEmpty
            & docker volume ls -q --filter "name=^gsm-$name-data$" | Should -BeNullOrEmpty
        }
    }

    Context 'Logging out' {
        It 'ends the session' {
            $r = Send-Form '/logout' -From '/'
            Get-FinalPath $r | Should -Be '/login'
            Get-FinalPath (Get-Page '/') | Should -Be '/login'
        }
    }
}
