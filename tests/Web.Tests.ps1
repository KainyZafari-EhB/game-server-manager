# Unit tests for the HTML helpers of the web interface (web/GsmWeb.psm1).
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    # Stand-in for Pode's token function, so the helpers run without a web server.
    function global:New-PodeCsrfToken { 'test-token' }
    Import-Module (Join-Path $PSScriptRoot '..' 'web' 'GsmWeb.psm1') -Force
}
AfterAll {
    Remove-Module GsmWeb -ErrorAction SilentlyContinue
    Remove-Item function:global:New-PodeCsrfToken -ErrorAction SilentlyContinue
    Clear-GsmTestEnvironment
}

Describe 'HTML encoding' {
    It 'encodes everything that goes into a page' {
        E '<script>"x" & y</script>' | Should -Be '&lt;script&gt;&quot;x&quot; &amp; y&lt;/script&gt;'
    }
}

Describe 'Status display' {
    It 'shows statuses in Dutch with a colour' -TestCases @(
        @{ Status = 'Running'; Label = 'Draait'; Class = 'ok' }
        @{ Status = 'Stopped'; Label = 'Gestopt'; Class = 'muted' }
        @{ Status = 'Crashed'; Label = 'Gecrasht'; Class = 'bad' }
        @{ Status = 'Recovered'; Label = 'Hersteld'; Class = 'info' }
        @{ Status = 'Unknown'; Label = 'Onbekend (host onbereikbaar)'; Class = 'warn' }
        @{ Status = 'Missing'; Label = 'Container ontbreekt'; Class = 'bad' }
    ) {
        Get-GsmStatusLabel $Status | Should -Be $Label
        Get-GsmBadgeHtml $Status | Should -Be "<span class=`"badge $Class`">$Label</span>"
    }
    It 'keeps unknown statuses as they are' {
        Get-GsmStatusLabel 'Whatever' | Should -Be 'Whatever'
    }
    It 'only colours warnings and errors in the logs' {
        Get-GsmLevelClass 'INFO' | Should -Be ''
        Get-GsmLevelClass 'WARNING' | Should -Be 'warn'
        Get-GsmLevelClass 'ERROR' | Should -Be 'bad'
        Get-GsmLevelClass 'DEBUG' | Should -Be 'muted'
    }
    It 'maps game ids to their display names' {
        (Get-GsmGameNameMap)['minecraft-java'] | Should -Be 'Minecraft (Java Edition)'
        (Get-GsmGameNameMap)['unturned'] | Should -Be 'Unturned'
    }
}

Describe 'Server buttons' {
    It 'offers Stop, not Start, for a running server' {
        $html = Get-GsmServerActionHtml -Name 'mc' -Status 'Running' -Detail
        $html | Should -Match '/servers/mc/stop'
        $html | Should -Match '/servers/mc/save'
        $html | Should -Not -Match '/servers/mc/start'
    }
    It 'offers Start, not Stop, for a stopped or crashed server' -TestCases @(@{ S = 'Stopped' }, @{ S = 'Crashed' }) {
        $html = Get-GsmServerActionHtml -Name 'mc' -Status $S
        $html | Should -Match '/servers/mc/start'
        $html | Should -Not -Match '/servers/mc/stop'
    }
    It 'offers no actions when the host is unreachable' {
        Get-GsmServerActionHtml -Name 'mc' -Status 'Unknown' | Should -Not -Match '<form'
    }
    It 'puts a CSRF token and a busy text in every button form' {
        $html = Get-GsmButtonHtml -Action '/x' -Label 'Go' -Busy 'Bezig...'
        $html | Should -Match 'name="pode.csrf" value="test-token"'
        $html | Should -Match 'data-busy="Bezig..."'
    }
    It 'encodes the server name in the URL' {
        Get-GsmServerActionHtml -Name 'a b' -Status 'Stopped' | Should -Match '/servers/a%20b/start'
    }
}

Describe 'Web server script' {
    It 'has no syntax errors' {
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..' 'web' 'Start-GsmWeb.ps1'), [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }
    It 'only calls exported module functions (private ones fail inside Pode)' {
        $exported = (Import-PowerShellDataFile (Join-Path $PSScriptRoot '..' 'GameServerManager' 'GameServerManager.psd1')).FunctionsToExport
        $helpers = (Get-Command -Module GsmWeb).Name
        $text = Get-Content (Join-Path $PSScriptRoot '..' 'web' 'Start-GsmWeb.ps1') -Raw
        $used = [regex]::Matches($text, '\b[A-Z][a-z]+-(?:Gsm|Game)[A-Za-z]+') | ForEach-Object Value | Sort-Object -Unique
        $used | Where-Object { $_ -notin $exported -and $_ -notin $helpers -and $_ -ne 'Start-GsmWeb' } | Should -BeNullOrEmpty
    }
}

Describe 'Action buttons' {
    BeforeAll {
        $script:Acts = @(
            [pscustomobject]@{ Id = 'give'; Group = 'Spelers'; Label = 'Item geven'; Description = 'Geef iets'; Confirm = $null; Available = $false; Reason = 'Hiervoor moeten cheats aan staan.'
                Fields = @(@{ Name = 'player'; Label = 'Speler'; Type = 'player' }, @{ Name = 'item'; Label = 'Item'; Type = 'catalog'; Catalog = 'item' }, @{ Name = 'amount'; Label = 'Aantal'; Type = 'number'; Min = 1; Max = 100; Default = 1 }) }
            [pscustomobject]@{ Id = 'day'; Group = 'Wereld'; Label = 'Dag'; Description = 'Maak het dag'; Confirm = $null; Available = $true; Reason = $null; Fields = @() }
            [pscustomobject]@{ Id = 'ban'; Group = 'Beheer'; Label = 'Verbannen'; Description = 'x'; Confirm = 'Zeker?'; Available = $true; Reason = $null
                Fields = @(@{ Name = 'player'; Label = 'Speler'; Type = 'player' }) }
        )
        $script:Html = Get-GsmActionHtml -Name 'my srv' -Actions $script:Acts -Catalogs @{ item = @([pscustomobject]@{ Id = 121; Name = 'Military <Knife>' }, [pscustomobject]@{ Id = $null; Name = 'APC' }) }
    }

    It 'groups the actions and posts each one with a CSRF token to the encoded server URL' {
        $script:Html | Should -BeLike '*<details class="action-group" open><summary>Spelers</summary>*<summary>Wereld</summary>*<details class="action-group"><summary>Beheer</summary>*'
        $script:Html | Should -BeLike '*action="/servers/my%20srv/action"*'
        ([regex]::Matches($script:Html, 'name="pode.csrf"')).Count | Should -Be 3
    }

    It 'disables an unavailable action and says why' {
        $script:Html | Should -BeLike '*<fieldset disabled><div class="action-title">Item geven*Hiervoor moeten cheats aan staan.*'
    }

    It 'makes a suggestion list with "Name (ID)", encoded' {
        $script:Html | Should -BeLike '*<datalist id="cat-item"><option value="Military &lt;Knife&gt; (121)"><option value="APC"></datalist>*'
        $script:Html | Should -BeLike '*list="cat-item"*'
    }

    It 'renders number limits, a default and a confirmation' {
        $script:Html | Should -BeLike '*type="number" required min="1" max="100" value="1"*'
        $script:Html | Should -BeLike "*onsubmit=`"return confirm('Zeker?')`"*"
    }

    It 'disables everything when the server is not running' {
        $off = Get-GsmActionHtml -Name 'x' -Actions $script:Acts -Running $false
        $off | Should -BeLike '*<button title="Maak het dag" data-busy="Bezig..." disabled>Dag</button>*'
    }
}

Describe 'Port check before starting' {
    It 'finds a program that listens only on IPv6 localhost (like Steam on 8080)' {
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::IPv6Loopback, 0)
        $l.Start()
        try {
            $port = $l.LocalEndpoint.Port
            @(Get-GsmPortUser -Port $port) | Should -Be @('::1')
        }
        finally { $l.Stop() }
    }

    It 'finds a program on IPv4 localhost' {
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $l.Start()
        try { @(Get-GsmPortUser -Port $l.LocalEndpoint.Port) | Should -Contain '127.0.0.1' }
        finally { $l.Stop() }
    }

    It 'returns nothing for a free port' {
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $l.Start(); $port = $l.LocalEndpoint.Port; $l.Stop()
        @(Get-GsmPortUser -Port $port) | Should -BeNullOrEmpty
    }
}

Describe 'Page helpers that use Pode' {
    BeforeAll {
        # Stand-ins for Pode's flash messages and the current request.
        $global:TestFlash = @{}
        function global:Add-PodeFlashMessage { param($Name, $Message) if (-not $global:TestFlash[$Name]) { $global:TestFlash[$Name] = [System.Collections.Generic.List[string]]::new() }; $global:TestFlash[$Name].Add($Message) }
        function global:Get-PodeFlashMessage { param($Name) $m = $global:TestFlash[$Name]; $global:TestFlash.Remove($Name); if ($m) { @($m) } }
    }
    AfterAll {
        Remove-Item function:global:Add-PodeFlashMessage, function:global:Get-PodeFlashMessage -ErrorAction SilentlyContinue
        Remove-Variable -Name TestFlash, WebEvent -Scope Global -ErrorAction SilentlyContinue
    }
    BeforeEach { $global:TestFlash = @{}; $global:WebEvent = $null }

    It 'colours every status' -TestCases @(
        @{ S = 'Running'; C = 'ok' }, @{ S = 'Healthy'; C = 'ok' }, @{ S = 'Recovered'; C = 'info' }, @{ S = 'Starting'; C = 'info' }
        @{ S = 'Stopped'; C = 'muted' }, @{ S = 'Unknown'; C = 'warn' }, @{ S = 'NotReady'; C = 'warn' }
        @{ S = 'Crashed'; C = 'bad' }, @{ S = 'Missing'; C = 'bad' }, @{ S = 'GaveUp'; C = 'bad' }
    ) {
        Get-GsmStatusClass $S | Should -Be $C
    }

    It 'puts the CSRF token in a hidden field' {
        Get-GsmCsrfFieldHtml | Should -Be '<input type="hidden" name="pode.csrf" value="test-token">'
    }

    It 'turns a successful action into a green message and returns its result' {
        Invoke-GsmWebAction -Success 'Gelukt.' -ScriptBlock { 42 } | Should -Be 42
        $global:TestFlash['info'] | Should -Be @('Gelukt.')
    }

    It 'turns a failing action into a red message with the cmdlet''s own reason' {
        Invoke-GsmWebAction -Success 'Gelukt.' -ScriptBlock { throw 'Onvoldoende RAM: 2 GB vrij, 4 GB nodig' } | Should -BeNullOrEmpty
        $global:TestFlash['error'] | Should -Be @('Onvoldoende RAM: 2 GB vrij, 4 GB nodig')
        $global:TestFlash['info'] | Should -BeNullOrEmpty
    }

    It 'records the logged-in user as the audit user of the request' {
        $global:WebEvent = @{ Auth = @{ User = @{ Name = 'docent' } } }
        Initialize-GsmWebRequest
        InModuleScope GameServerManager { Get-GsmAuditUser } | Should -Be 'docent'
        Set-GsmAuditUser -UserName $null
    }

    It 'turns every field with a list into a search list that works on a phone' {
        $page = ConvertTo-GsmPage -Title 't' -Body '<input id="x" list="l">'
        $page | Should -BeLike "*querySelectorAll('input[[]list[]]')*role', 'combobox'*"
        $page | Should -BeLike '*.combo-list{*'
    }
    It 'builds a page: title, menu with the active item, the user, and encoded messages' {
        $global:WebEvent = @{ Auth = @{ User = @{ Name = 'kz<b>' } } }
        Add-PodeFlashMessage -Name 'error' -Message 'Fout <script>'
        Add-PodeFlashMessage -Name 'console' -Message '> list'
        $page = ConvertTo-GsmPage -Title 'Hosts' -Body '<p>inhoud</p>' -Active '/hosts'
        $page | Should -BeLike '<!doctype html>*<title>Hosts - Game Server Manager</title>*'
        $page | Should -BeLike '*<a href="/hosts" class="active">Hosts</a>*'
        $page | Should -BeLike '*kz&lt;b&gt;*Afmelden*'
        $page | Should -BeLike '*<div class="flash error">Fout &lt;script&gt;</div>*'
        $page | Should -BeLike '*<pre class="console">&gt; list</pre>*'
        $page | Should -BeLike '*<p>inhoud</p>*'
        $page | Should -BeLike '*prefers-color-scheme: dark*'
    }

    It 'shows no menu on the login page (nobody logged in)' {
        $page = ConvertTo-GsmPage -Title 'Aanmelden'
        $page | Should -Not -BeLike '*<nav>*'
    }
}

Describe 'Whitelist section' {
    It 'shows on, the players with a remove button each, and an add form' {
        $html = Get-GsmWhitelistHtml -Name 'survival' -Whitelist ([pscustomobject]@{ Enabled = $true; Players = @('Alex', 'Notch') }) -Running $true
        $html | Should -BeLike '*<span class="badge ok">Aan</span>*'
        $html | Should -BeLike '*value="off"*Whitelist uitzetten*'
        ([regex]::Matches($html, 'value="remove"')).Count | Should -Be 2
        $html | Should -BeLike '*name="player" value="Notch"*'
        $html | Should -BeLike '*action="/servers/survival/whitelist"*'
        $html.Contains('pattern="[A-Za-z0-9_]{3,16}"') | Should -BeTrue
        $html | Should -BeLike '*name="pode.csrf"*'
        $html | Should -Not -BeLike '*disabled*'
    }
    It 'offers to turn it on when it is off, and says nobody is on the list' {
        $html = Get-GsmWhitelistHtml -Name 'survival' -Whitelist ([pscustomobject]@{ Enabled = $false; Players = @() }) -Running $true
        $html | Should -BeLike '*badge warn">Uit*Iedereen die het adres kent*'
        $html | Should -BeLike '*value="on" class="primary"*Whitelist aanzetten*'
        $html | Should -BeLike '*Nog niemand op de lijst.*'
    }
    It 'shows the list but disables changes while the server is stopped' {
        $html = Get-GsmWhitelistHtml -Name 'survival' -Whitelist ([pscustomobject]@{ Enabled = $null; Players = @('Notch') }) -Running $false
        $html | Should -BeLike '*Onbekend*nog nooit gestart*'
        $html | Should -BeLike '*De server staat uit.*'
        $html | Should -BeLike '*Notch*'
        ([regex]::Matches($html, ' disabled')).Count | Should -Be 4   # toggle, remove, input, add
    }
    It 'encodes player names' {
        $html = Get-GsmWhitelistHtml -Name 'survival' -Whitelist ([pscustomobject]@{ Enabled = $true; Players = @('<b>x') }) -Running $true
        $html | Should -Not -BeLike '*<b>x*'
        $html | Should -BeLike '*&lt;b&gt;x*'
    }
}

Describe 'Live output' {
    It 'returns the new lines and the stamp to continue from' {
        $lines = @([pscustomobject]@{ Time = [datetime]'2026-12-09 10:00:01'; Stamp = 's1'; Text = 'een' }, [pscustomobject]@{ Time = [datetime]'2026-12-09 10:00:02'; Stamp = 's2'; Text = '<twee>' })
        $j = ConvertTo-GsmOutputJson -Lines $lines -After 's0'
        $j.after | Should -Be 's2'
        $j.lines[1].text | Should -Be '<twee>'
        $j.lines[0].time | Should -Be '10:00:01'
        ($j | ConvertTo-Json -Depth 4 | ConvertFrom-Json).lines.Count | Should -Be 2
    }
    It 'keeps the old stamp when there is nothing new, and still sends a list' {
        $j = ConvertTo-GsmOutputJson -Lines @() -After 's0'
        $j.after | Should -Be 's0'
        ($j | ConvertTo-Json -Depth 4) | Should -Match '"lines":\s*\[\s*\]'
    }
    It 'points the output box at the server and does not put output in the HTML itself' {
        $html = Get-GsmLiveOutputHtml -Name 'my server'
        $html | Should -BeLike '*data-src="/servers/my%20server/output"*'
        $html | Should -BeLike '*textContent*'   # lines are added as text, never as HTML
        $html | Should -Not -BeLike '*innerHTML*'
    }
}

Describe 'Usage charts' {
    BeforeAll {
        $script:t0 = [datetime]'2026-12-09 10:00'
        $script:pts = foreach ($i in 0..9) { [pscustomobject]@{ Time = $t0.AddMinutes($i); Value = $i * 10 } }
    }
    It 'rounds the top of the axis up to a round number' -TestCases @(
        @{ V = 87; Max = 100 }, @{ V = 130; Max = 200 }, @{ V = 2100; Max = 2500 }, @{ V = 0; Min = 10; Max = 10 }
    ) {
        $min = if ($Min) { $Min } else { 1 }
        Get-GsmNiceMax -Value $V -Minimum $min | Should -Be $Max
    }
    It 'averages neighbours when there are too many points' {
        $many = foreach ($i in 0..999) { [pscustomobject]@{ Time = $t0.AddMinutes($i); Value = 5 } }
        $few = @(Select-GsmChartPoint -Points $many -Max 100)
        $few.Count | Should -BeLessOrEqual 100
        $few[0].Value | Should -Be 5
        @(Select-GsmChartPoint -Points $pts -Max 100).Count | Should -Be 10
    }
    It 'draws one line with the latest value and a readout for hover and keyboard' {
        $html = Get-GsmChartHtml -Id 'c' -Title 'CPU' -Unit '%' -Points $pts -From $t0 -To $t0.AddMinutes(9)
        $html | Should -BeLike '*<svg*role="img"*tabindex="0"*'
        $html | Should -BeLike '*nu 90 %*'
        ([regex]::Matches($html, '<path d="M')).Count | Should -Be 1
        ([regex]::Match($html, '<path d="([^"]+)"').Groups[1].Value -split ' ' | Where-Object { $_ -like 'M*' }).Count | Should -Be 1
    }
    It 'breaks the line where measurements are missing (server was off)' {
        $gap = @($pts[0..4]) + @($pts[5..9] | ForEach-Object { [pscustomobject]@{ Time = $_.Time.AddHours(2); Value = $_.Value } })
        $html = Get-GsmChartHtml -Id 'c' -Title 'CPU' -Unit '%' -Points $gap -From $t0 -To $t0.AddHours(3)
        ([regex]::Match($html, '<path d="([^"]+)"').Groups[1].Value -split ' ' | Where-Object { $_ -like 'M*' }).Count | Should -Be 2
    }
    It 'says when there are no measurements yet' {
        Get-GsmChartHtml -Id 'c' -Title 'CPU' -Unit '%' -Points @() -From $t0 -To $t0.AddHours(1) | Should -BeLike '*Nog geen metingen*'
    }
    It 'shows CPU and memory, the period choice and a table' {
        $samples = foreach ($i in 0..5) { [pscustomobject]@{ Time = $t0.AddMinutes($i); CpuPercent = 20 + $i; MemoryMB = 1000 + $i; MemoryLimitMB = 8192 } }
        $html = Get-GsmUsageHtml -Name 'my server' -Samples $samples -Hours 6 -Now $t0.AddMinutes(5)
        $html | Should -BeLike '*id="chart-cpu"*id="chart-mem"*'
        $html | Should -BeLike '*href="/servers/my%20server?hours=6#gebruik" class="active"*'
        $html | Should -BeLike '*8 GB geheugen beschikbaar*'
        $html | Should -BeLike '*<th>CPU (%)</th>*<td>25</td><td>1005</td>*'
        $html | Should -Not -BeLike '*innerHTML*'
    }
}

Describe 'Update section' {
    It 'shows the image, asks first, and can check now' {
        $html = Get-GsmUpdateHtml -Name 'mc' -Image 'itzg/minecraft-server:latest' -Running
        $html | Should -BeLike '*<code>itzg/minecraft-server:latest</code>*'
        $html | Should -BeLike '*action="/servers/mc/update"*confirm(*verliezen even de verbinding*'
        $html | Should -BeLike '*action="/servers/mc/update-check"*'
        $html | Should -BeLike '*Nog niet gecontroleerd*'
    }
    It 'shows a new version prominently' {
        $check = [pscustomobject]@{ At = '2026-12-09T10:00:00'; Available = $true
            Image = [pscustomobject]@{ Available = $true; Error = $null }; Game = [pscustomobject]@{ Available = $true; Failed = $false; Installed = '100'; Latest = '200'; Error = $null } }
        $html = Get-GsmUpdateHtml -Name 'ut' -Image 'x' -UpdateCheck $check
        $html | Should -BeLike '*flash warn*nieuwe versie beschikbaar*build <code>200</code> (nu <code>100</code>)*Docker-image*'
        $html | Should -BeLike '*button class="primary"*Bijwerken en herstarten*'
    }
    It 'says the newest version is installed' {
        $check = [pscustomobject]@{ At = '2026-12-09T10:00:00'; Available = $false; Image = [pscustomobject]@{ Available = $false; Error = $null }; Game = $null }
        Get-GsmUpdateHtml -Name 'mc' -Image 'x' -UpdateCheck $check | Should -BeLike '*badge ok*Nieuwste versie*'
    }
    It 'shows a failed or rolled back update in red with the reason' {
        $last = [pscustomobject]@{ At = '2026-12-09T10:00:00'; Result = 'RolledBack'; Error = 'niet klaar binnen 300 s' }
        Get-GsmUpdateHtml -Name 'mc' -Image 'x' -LastUpdate $last | Should -BeLike '*flash error*teruggezet: niet klaar binnen 300 s*'
        $last = [pscustomobject]@{ At = '2026-12-09T10:00:00'; Result = 'GameFailed'; Error = 'Steam kon niet' }
        Get-GsmUpdateHtml -Name 'mc' -Image 'x' -LastUpdate $last | Should -BeLike '*flash error*mislukt: Steam kon niet*'
    }
    It 'reads missing properties without errors' {
        Get-GsmWebProperty -Object ([pscustomobject]@{ A = 1 }) -Name 'B' | Should -BeNullOrEmpty
        Get-GsmWebProperty -Object @{ A = 1 } -Name 'A' | Should -Be 1
    }
}

Describe 'Back-up copy section' {
    It 'asks for a second host when there is none' {
        Get-GsmBackupCopyHtml -Name 'mc' | Should -BeLike '*tweede host*'
    }
    It 'offers the other hosts, with no copy selected yet' {
        $html = Get-GsmBackupCopyHtml -Name 'mc' -OtherHosts 'pc2', 'pc3'
        $html | Should -BeLike '*action="/servers/mc/backup-copy"*<option value="pc2">pc2</option>*'
        $html | Should -Not -BeLike '*backup-copy-now*'
    }
    It 'lists the copies with a button that restores from the other host' {
        $c = [pscustomobject]@{ Name = 'mc-20261209-100000-scheduled.tar.gz'; CreatedAt = [datetime]'2026-12-09 10:00'; Label = 'scheduled'; SizeMB = 1.5 }
        $html = Get-GsmBackupCopyHtml -Name 'mc' -OtherHosts 'pc2' -CopyTo 'pc2' -Copies $c
        $html | Should -BeLike '*<option value="pc2" selected>*'
        $html | Should -BeLike '*name="fromHost" value="pc2"*Terughalen*'
        $html | Should -BeLike '*backup-copy-now*'
    }
    It 'says when the copy host cannot be reached' {
        Get-GsmBackupCopyHtml -Name 'mc' -OtherHosts 'pc2' -CopyTo 'pc2' -CopiesError 'timeout' | Should -BeLike '*niet bereikbaar: timeout*'
    }
}

Describe 'Move section' {
    It 'asks for a second host when there is none' {
        Get-GsmMoveHtml -Name 'mc' | Should -BeLike '*tweede host*'
    }
    It 'offers the other hosts and asks before moving' {
        $html = Get-GsmMoveHtml -Name 'mc' -OtherHosts 'pc2'
        $html | Should -BeLike '*action="/servers/mc/move"*confirm(*<option value="pc2">pc2</option>*'
    }
}

Describe 'Start page' {
    BeforeAll {
        $script:servers = @(
            [pscustomobject]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Status = 'Running'; Players = '2/20'; Error = $null }
            [pscustomobject]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Status = 'Stopped'; Players = $null; Error = $null }
            [pscustomobject]@{ Name = 'fac'; Game = 'factorio'; Host = 'pc2'; Status = 'Crashed'; Players = $null; Error = 'exit code 1' }
        )
    }
    It 'counts running, stopped and problem servers' {
        $html = Get-GsmHomeHtml -Servers $servers -GameNames @{ 'minecraft-java' = 'Minecraft (Java Edition)' }
        $html | Should -BeLike '*<b>1</b><span>draaien</span>*<b>1</b><span>gestopt</span>*tile bad*<b>1</b><span>probleem</span>*'
    }
    It 'lists servers that need attention first, with the reason' {
        $html = Get-GsmHomeHtml -Servers $servers
        $html | Should -BeLike '*id="aandacht"*href="/servers/fac"*exit code 1*'
    }
    It 'shows on the card when a newer version is available' {
        $s = [pscustomobject]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Status = 'Running'; Players = $null; Error = $null; UpdateAvailable = $true }
        Get-GsmHomeHtml -Servers $s | Should -BeLike '*href="/servers/mc#versie">Nieuwe versie beschikbaar*'
    }
    It 'shows every server as a card with its buttons and a link to joining' {
        $html = Get-GsmHomeHtml -Servers $servers -GameNames @{ 'minecraft-java' = 'Minecraft (Java Edition)' }
        $html | Should -BeLike '*class="card"*Minecraft (Java Edition)*2/20 spelers*action="/servers/mc/stop"*href="/servers/mc#join"*'
        $html | Should -BeLike '*action="/servers/ut/start"*'
    }
    It 'has no attention box when all is well, and a hint without servers or warnings' {
        $html = Get-GsmHomeHtml -Servers @($servers[0])
        $html | Should -Not -BeLike '*id="aandacht"*'
        $html | Should -BeLike '*Geen waarschuwingen*'
        Get-GsmHomeHtml | Should -BeLike '*nog geen servers*'
    }
    It 'shows the latest warnings and links to the phone guide' {
        $e = [pscustomobject]@{ timestamp = '2026-12-09T10:00:00'; level = 'ERROR'; server = 'mc'; message = 'Back-up <mislukt>' }
        $html = Get-GsmHomeHtml -Servers $servers -Events $e
        $html | Should -BeLike '*class="bad"*Back-up &lt;mislukt&gt;*'
        $html | Should -BeLike '*href="/help/gsm"*'
    }
}

Describe 'Phone guide' {
    It 'warns when the web interface only listens on this computer' {
        Get-GsmPhoneAccessHtml -ListenAddress 'localhost' -Port 8765 -LanAddresses '192.168.0.185' | Should -BeLike '*flash warn*-Address 0.0.0.0*'
    }
    It 'shows the address to type on the phone' {
        Get-GsmPhoneAccessHtml -ListenAddress '0.0.0.0' -Port 8765 -LanAddresses '192.168.0.185' | Should -BeLike '*http://192.168.0.185:8765*'
        Get-GsmPhoneAccessHtml -ListenAddress '0.0.0.0' -Port 8765 | Should -BeLike '*Geen adres*'
    }
    It 'only returns home network addresses' {
        foreach ($ip in @(Get-GsmLanAddress)) { $ip | Should -Match '^(10\.|172\.(1[6-9]|2\d|3[01])\.|192\.168\.)' }
    }
    It 'renders the guide from docs/ with its title apart' {
        $g = ConvertTo-GsmGuideHtml -Path (Join-Path $PSScriptRoot '..' 'docs' 'gsm-verbinden.md')
        $g.Title | Should -Be 'De webinterface op je gsm gebruiken'
        $g.Html | Should -Not -BeLike '*<h1*'
        $g.Html | Should -BeLike '*New-NetFirewallRule*'
    }
}

Describe 'Internet guides with the server''s own values' {
    It 'fills in the ports and address of a server, with both Unturned ports as a range' {
        $gp = InModuleScope GameServerManager { Get-GameProfile -Id unturned }
        $v = Get-GsmGuideValue -GameProfile $gp -Name 'mijn srv' -Ports 'udp/28015, udp/28016' -Address '192.168.0.10'
        $v.poort | Should -Be '28015'
        $v.poort2 | Should -Be '28016'
        $v.poortbereik | Should -Be '28015-28016'
        $v.protocol | Should -Be 'UDP'
        $v.adres | Should -Be '192.168.0.10:28015'
        $v.serverpagina | Should -Be '/servers/mijn%20srv'
    }
    It 'uses the game''s default ports and an example address without a server' {
        $gp = InModuleScope GameServerManager { Get-GameProfile -Id minecraft-java }
        $v = Get-GsmGuideValue -GameProfile $gp
        $v.poort | Should -Be '25565'
        $v.protocol | Should -Be 'TCP'
        $v.poortbereik | Should -Be '25565'
        $v.ip | Should -Match '^192\.168\.'
    }
    It 'leaves no placeholder in either guide' -TestCases @(@{ Game = 'minecraft-java'; File = 'minecraft-internet.md' }, @{ Game = 'unturned'; File = 'unturned-internet.md' }) {
        param($Game, $File)
        $gp = InModuleScope GameServerManager -Parameters @{ G = $Game } { param($G) Get-GameProfile -Id $G }
        $g = ConvertTo-GsmGuideHtml -Path (Join-Path $PSScriptRoot '..' 'docs' $File) -Values (Get-GsmGuideValue -GameProfile $gp -Name 'x')
        $g.Html | Should -Not -Match '\{[a-z0-9]+\}'
    }
    It 'gives each table cell its column name, so stacked rows on a phone stay readable' {
        $gp = InModuleScope GameServerManager { Get-GameProfile -Id minecraft-java }
        $g = ConvertTo-GsmGuideHtml -Path (Join-Path $PSScriptRoot '..' 'docs' 'minecraft-internet.md') -Values (Get-GsmGuideValue -GameProfile $gp)
        $g.Html | Should -BeLike '*<td data-label="Moeilijkheid">Makkelijk</td>*'
        $g.Html | Should -BeLike '*<td data-label="Wat je invult"><code>25565</code></td>*'
    }
}

Describe 'Minecraft action buttons' {
    BeforeAll {
        $script:mcActs = InModuleScope GameServerManager {
            $p = Get-GameProfile -Id minecraft-java
            foreach ($a in $p.Actions) {
                [pscustomobject]@{ Id = $a.Id; Group = $a.Group; Label = $a.Label; Description = $a.Description; Fields = @($a['Fields'] | Where-Object { $_ }); Confirm = $a['Confirm']; NeedsCheats = $false; Available = $true; Reason = $null }
            }
        }
        $script:mcHtml = Get-GsmActionHtml -Name 'mc' -Actions $mcActs
    }
    It 'gives the item field the item list of the server, and any item can still be typed' {
        $html = Get-GsmActionHtml -Name 'mc' -Actions $mcActs -Catalogs @{ item = @([pscustomobject]@{ Id = 'diamond_sword'; Name = 'Diamond Sword' }) }
        $html | Should -BeLike '*id="f-give-item"*list="cat-item"*<datalist id="cat-item"><option value="Diamond Sword (diamond_sword)">*'
        $mcHtml | Should -BeLike '*id="f-give-item"*'
        $mcHtml | Should -Not -BeLike '*list="cat-item"*'
    }
    It 'asks for a player name, not a Steam ID' {
        $mcHtml | Should -BeLike '*class="player"*placeholder="spelersnaam"*'
        $mcHtml | Should -Not -BeLike '*Steam ID*'
    }
    It 'has the usual buttons in their groups' {
        foreach ($label in 'Item geven', 'Spelmodus', 'Dag', 'Weer', 'Wie is online?', 'Speler verbannen') { $mcHtml | Should -BeLike "*$label*" }
    }
}

Describe 'Game form' {
    It 'is empty for a new game and asks for an Id' {
        $html = Get-GsmGameFormHtml
        $html | Should -Match 'name="id" required'
        $html | Should -Match 'Game toevoegen'
        $html | Should -Not -Match 'name="replace"'
    }
    It 'is filled in for an own game, shows a literal ready text as text and encodes every value' {
        $p = [pscustomobject]@{
            Id = 'evil'; DisplayName = '<b>Evil</b>'; Image = 'nginx'; DataPath = '/data'
            Ports = @(@{ Name = 'game'; ContainerPort = 7777; Protocol = 'tcp' }, @{ Name = 'query'; ContainerPort = 7778; Protocol = 'udp' })
            Environment = @{ A = '"x"' }; MinResources = @{ MemoryGB = 3; CpuCores = 2; DiskGB = 9 }
            ReadyPattern = [regex]::Escape('Ready (x)'); StartupTimeoutSeconds = 600
        }
        $html = Get-GsmGameFormHtml -GameProfile $p
        $html | Should -Match 'name="replace" value="1"'
        $html | Should -Match '&lt;b&gt;Evil&lt;/b&gt;'
        $html | Should -Not -Match '<b>Evil'
        $html | Should -Match 'value="Ready \(x\)"'
        $html | Should -Not -Match 'name="readyIsRegex" value="1" checked'
        $html | Should -Match 'value="query 7778/udp"'
        $html | Should -Match 'A=&quot;x&quot;'
        $html | Should -Match 'name="startupMinutes" type="number" min="1" max="120" value="10"'
    }
    It 'keeps a real regular expression as a regex' {
        $p = [pscustomobject]@{ Id = 'rx'; DisplayName = 'Rx'; Image = 'nginx'; DataPath = '/d'; Ports = @(@{ Name = 'game'; ContainerPort = 1; Protocol = 'tcp' })
            MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 }; ReadyPattern = 'Done \(\d+s\)' }
        Get-GsmGameFormHtml -GameProfile $p | Should -Match 'name="readyIsRegex" value="1" checked'
    }
}
