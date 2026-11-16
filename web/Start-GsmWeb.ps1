#Requires -Version 7.4
#Requires -Modules Pode
<#
.SYNOPSIS
    Starts the web interface (Pode) for the Game Server Manager.
.DESCRIPTION
    Every page only calls cmdlets from the GameServerManager module and shows the result.
    Login is required (users: Set-GsmWebUser). Every action is recorded in the audit trail
    with the logged-in user. A timer runs the scheduler (monitor, autosaves, backups,
    log rotation, daily report) every HealthCheckIntervalSeconds.
.EXAMPLE
    Set-GsmWebUser -UserName kainy -Password (Read-Host -AsSecureString 'Wachtwoord')
    ./web/Start-GsmWeb.ps1                 # http://localhost:8080
    ./web/Start-GsmWeb.ps1 -Address 0.0.0.0 -Port 8080   # reachable from other devices
#>
# The browser sends the login and server passwords as plain form fields; they are turned into a
# SecureString straight away and never stored or logged.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '')]
# NoScheduler is used inside the Pode server script block, which the analyzer does not follow.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'NoScheduler')]
param(
    [string]$Address,
    [int]$Port,
    [switch]$NoScheduler
)
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot '..' 'GameServerManager' 'GameServerManager.psd1'
$webModulePath = Join-Path $PSScriptRoot 'GsmWeb.psm1'
Import-Module $modulePath -Force

if (-not (Get-GsmWebUser)) {
    throw "Er is nog geen webgebruiker. Maak er eerst een: Set-GsmWebUser -UserName <naam> -Password (Read-Host -AsSecureString 'Wachtwoord')"
}
$settings = Get-GsmSetting
if (-not $Address) { $Address = $settings.Web.Address }
if (-not $Port) { $Port = $settings.Web.Port }
$interval = [math]::Max(10, [int]$settings.HealthCheckIntervalSeconds)

# Session secret: generated once, kept in the config folder (outside the repository).
$secretFile = Join-Path (Initialize-GsmConfig) 'web-secret.txt'
if (-not (Test-Path $secretFile)) {
    [Convert]::ToBase64String([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)) | Set-Content -Path $secretFile
}
$secret = (Get-Content -Path $secretFile -Raw).Trim()

Start-PodeServer -Threads 4 -RootPath $PSScriptRoot -ScriptBlock {
    Add-PodeEndpoint -Address $Address -Port $Port -Protocol Http
    New-PodeLoggingMethod -Terminal | Enable-PodeErrorLogging

    Import-PodeModule -Path $modulePath
    Import-PodeModule -Path $webModulePath

    Enable-PodeSessionMiddleware -Secret $secret -Duration 7200 -Extend
    Enable-PodeCsrfMiddleware

    New-PodeAuthScheme -Form | Add-PodeAuth -Name 'Login' -FailureUrl '/login' -SuccessUrl '/' -ScriptBlock {
        param($username, $password)
        $secure = ConvertTo-SecureString -String "$password" -AsPlainText -Force
        if (Test-GsmWebCredential -UserName $username -Password $secure) {
            return @{ User = @{ Name = $username } }
        }
        @{ Message = 'Ongeldige gebruikersnaam of wachtwoord.' }
    }

    if (-not $NoScheduler) {
        Add-PodeTimer -Name 'scheduler' -Interval $interval -ScriptBlock {
            Set-GsmAuditUser -UserName 'scheduler'
            try { Invoke-GsmScheduledTask | Out-Null }
            catch { $_ | Write-PodeErrorLog }
        }
    }

    # --- Login -----------------------------------------------------------------------
    Add-PodeRoute -Method Get -Path '/login' -Authentication Login -Login -ScriptBlock {
        $err = @(Get-PodeFlashMessage -Name 'auth-error')
        $msg = if ($err) { "<div class=`"flash error`">$(E $err[0])</div>" } else { '' }
        $body = @"
<section style="max-width:420px">$msg
<form method="post" action="/login">$(Get-GsmCsrfFieldHtml)
<label for="username">Gebruikersnaam</label><input id="username" name="username" autocomplete="username" required autofocus>
<label for="password">Wachtwoord</label><input id="password" name="password" type="password" autocomplete="current-password" required>
<p><button class="primary">Aanmelden</button></p></form></section>
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Aanmelden' -Body $body)
    }
    Add-PodeRoute -Method Post -Path '/login' -Authentication Login -Login
    Add-PodeRoute -Method Post -Path '/logout' -Authentication Login -Logout

    # --- Servers -----------------------------------------------------------------------
    Add-PodeRoute -Method Get -Path '/' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $servers = @()
        try { $servers = @(Get-GameServer) } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message }
        $gameNames = Get-GsmGameNameMap
        $rows = foreach ($s in $servers) {
            $n = [uri]::EscapeDataString($s.Name)
            $game = if ($gameNames.ContainsKey($s.Game)) { $gameNames[$s.Game] } else { $s.Game }
            $err = if ($s.Error) { "<div class=`"hint bad`">$(E $s.Error)</div>" } else { '' }
            "<tr><td data-label=`"Naam`"><a href=`"/servers/$n`">$(E $s.Name)</a></td><td data-label=`"Game`">$(E $game)</td><td data-label=`"Host`">$(E $s.Host)</td>" +
            "<td data-label=`"Status`">$(Get-GsmBadgeHtml $s.Status)$err</td><td data-label=`"Poorten`">$(E $s.Ports)</td><td>$(Get-GsmServerActionHtml -Name $s.Name -Status $s.Status)</td></tr>"
        }
        if (-not $rows) { $rows = '<tr><td colspan="6" class="muted">Nog geen servers. <a href="/servers/new">Maak er een aan.</a></td></tr>' }
        $body = "<section id=`"servers`" data-live><table class=`"cards`"><thead><tr><th>Naam</th><th>Game</th><th>Host</th><th>Status</th><th>Poorten</th><th></th></tr></thead><tbody>$($rows -join '')</tbody></table>" +
            "<p class=`"hint`">Wordt elke 15 seconden vanzelf bijgewerkt.</p></section>"
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Servers' -Body $body -Active '/')
    }

    Add-PodeRoute -Method Get -Path '/servers/new' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $games = (Get-GameProfile | ForEach-Object {
            # data-password / data-port: the form shows the password field and default port per game.
            $pw = if ($_.PasswordFile -or $_.PasswordEnv) { '1' } else { '0' }
            $port = @($_.Ports)[0]
            "<option value=`"$(E $_.Id)`" data-password=`"$pw`" data-port=`"$(E $port.DefaultHostPort)/$(E $port.Protocol)`">$(E $_.DisplayName)</option>"
        }) -join ''
        $hosts = (Get-GsmHost | ForEach-Object { "<option value=`"$(E $_.Name)`">$(E $_.Name) ($(E $_.Address))</option>" }) -join ''
        $body = @"
<section><form method="post" action="/servers">$(Get-GsmCsrfFieldHtml)
<div class="grid">
<div><label for="name">Naam</label><input id="name" name="name" required pattern="[a-z0-9][a-z0-9-]{1,30}" placeholder="survival">
<div class="hint">Kleine letters, cijfers en '-'</div></div>
<div><label for="game">Game</label><select id="game" name="game">$games</select></div>
<div><label for="host">Host</label><select id="host" name="host">$hosts</select></div>
<div><label for="memory">Geheugen (GB, leeg = minimum)</label><input id="memory" name="memory" type="number" min="1" max="256"></div>
<div><label for="port">Poort (leeg = automatisch)</label><input id="port" name="port" type="number" min="1" max="65535">
<div class="hint" id="portHint"></div></div>
<div id="passwordField"><label for="password">Wachtwoord (optioneel)</label><input id="password" name="password" type="password" autocomplete="new-password">
<div class="hint">Spelers hebben dit nodig om te verbinden.</div></div>
<div><label for="autosave">Autosave (minuten, 0 = uit)</label><input id="autosave" name="autosave" type="number" min="0" value="15"></div>
<div><label for="backupInterval">Back-up elke (minuten, 0 = uit)</label><input id="backupInterval" name="backupInterval" type="number" min="0" value="360"></div>
<div><label for="retention">Back-ups bewaren</label><input id="retention" name="retention" type="number" min="1" max="100" value="7"></div>
</div>
<p><button class="primary" data-busy="Bezig met installeren...">Installeren</button></p>
<p class="hint">De eerste keer wordt het image gedownload; dat kan enkele minuten duren.</p>
<div class="busy-note flash info">De server wordt ge&iuml;nstalleerd en gestart. Laat deze pagina open; je gaat vanzelf verder als het klaar is.</div>
</form></section>
<script>
// Password only for games that support it; show the default port of the chosen game.
const game = document.getElementById('game');
function updateGame() {
  const o = game.selectedOptions[0];
  const pw = o.dataset.password === '1';
  document.getElementById('passwordField').style.display = pw ? '' : 'none';
  if (!pw) document.getElementById('password').value = '';
  document.getElementById('portHint').textContent = 'Standaard ' + o.dataset.port + ', of de eerstvolgende vrije poort';
}
game.addEventListener('change', updateGame); updateGame();
</script>
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Nieuwe server' -Body $body -Active '/servers/new')
    }

    Add-PodeRoute -Method Post -Path '/servers' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $d = $WebEvent.Data
        $params = @{
            Name = "$($d['name'])"; Game = "$($d['game'])"; HostName = "$($d['host'])"
            AutosaveMinutes = [int]"0$($d['autosave'])"; BackupIntervalMinutes = [int]"0$($d['backupInterval'])"
            BackupRetention = [math]::Max(1, [int]"0$($d['retention'])")
        }
        if ("$($d['memory'])") { $params.MemoryGB = [int]$d['memory'] }
        if ("$($d['port'])") { $params.Port = @{ game = [int]$d['port'] } }
        if ("$($d['password'])") { $params.Password = ConvertTo-SecureString -String "$($d['password'])" -AsPlainText -Force }
        $created = Invoke-GsmWebAction -Success "Server '$($params.Name)' is aangemaakt en gestart." -ScriptBlock { New-GameServer @params }
        if ($created) { Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($params.Name))" } else { Move-PodeResponseUrl -Url '/servers/new' }
    }

    Add-PodeRoute -Method Get -Path '/servers/:name' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        try { $s = Get-GameServer -Name $name } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message; Move-PodeResponseUrl -Url '/'; return }
        $n = [uri]::EscapeDataString($name)
        $gameNames = Get-GsmGameNameMap
        $game = if ($gameNames.ContainsKey($s.Game)) { $gameNames[$s.Game] } else { $s.Game }
        $health = try { $h = Test-GameServerHealth -Name $name; "Draait: $(if ($h.Running) {'ja'} else {'nee'}) &middot; Klaar: $(if ($h.Ready) {'ja'} else {'nee'})" } catch { "<span class=`"bad`">$(E $_.Exception.Message)</span>" }
        $backups = try { @(Get-GameServerBackup -Name $name) } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message; @() }
        $brows = foreach ($b in $backups) {
            $restore = "<form method=`"post`" action=`"/servers/$n/restore`" class=`"inline`" onsubmit=`"return confirm('De huidige wereld wordt vervangen door deze back-up. Doorgaan?')`">$(Get-GsmCsrfFieldHtml)<input type=`"hidden`" name=`"backup`" value=`"$(E $b.Name)`"><button data-busy=`"Herstellen...`">Herstellen</button></form>"
            "<tr><td data-label=`"Gemaakt`">$(E $b.CreatedAt.ToString('yyyy-MM-dd HH:mm:ss'))</td><td data-label=`"Soort`">$(E $b.Label)</td><td data-label=`"Grootte`">$(E $b.SizeMB) MB</td><td>$restore</td></tr>"
        }
        if (-not $brows) { $brows = '<tr><td colspan="4" class="muted">Nog geen back-ups.</td></tr>' }
        $logs = @(Get-GsmLog -Server $name -Since (Get-Date).AddDays(-2) -First 15)
        $lrows = foreach ($l in $logs) {
            "<tr class=`"$(Get-GsmLevelClass $l.level)`"><td class=`"time`" data-label=`"Tijd`">$(E ([datetime]$l.timestamp).ToString('dd/MM HH:mm:ss'))</td><td data-label=`"Niveau`">$(E $l.level)</td><td data-label=`"Gebruiker`">$(E $l.user)</td><td data-label=`"Bericht`">$(E $l.message)</td></tr>"
        }
        $body = @"
<section id="status" data-live><table>
<tr><th>Status</th><td>$(Get-GsmBadgeHtml $s.Status)$(if ($s.Error) { "<div class=`"hint bad`">$(E $s.Error)</div>" })</td></tr>
<tr><th>Game</th><td>$(E $game)</td></tr><tr><th>Host</th><td>$(E $s.Host)</td></tr>
<tr><th>Poorten</th><td>$(E $s.Ports)</td></tr><tr><th>Healthcheck</th><td>$health</td></tr>
</table>
<p>$(Get-GsmServerActionHtml -Name $name -Status $s.Status -Detail)</p></section>
<section><h2>Console</h2>
<form method="post" action="/servers/$n/console">$(Get-GsmCsrfFieldHtml)<label for="command">Commando</label>
<input id="command" name="command" placeholder="say Hallo iedereen" required> <button data-busy="Versturen...">Versturen</button></form></section>
<section><h2>Back-ups</h2><table class="cards"><thead><tr><th>Gemaakt</th><th>Soort</th><th>Grootte</th><th></th></tr></thead><tbody>$($brows -join '')</tbody></table></section>
<section><h2>Recente logs</h2><table class="cards"><tbody>$($lrows -join '')</tbody></table><p><a href="/logs?server=$n">Alle logs van deze server</a></p></section>
<section><h2>Verwijderen</h2>
<form method="post" action="/servers/$n/remove" onsubmit="return confirm('Server $(E $name) verwijderen?')">$(Get-GsmCsrfFieldHtml)
<label><input type="checkbox" name="keepData" value="1" checked> Wereld-data behouden</label>
<label><input type="checkbox" name="removeBackups" value="1"> Ook de back-ups verwijderen</label>
<p><button class="danger" data-busy="Verwijderen...">Server verwijderen</button></p></form></section>
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title "Server $name" -Body $body)
    }

    # One route per action; each only calls the matching cmdlet.
    $actions = @{
        start  = @{ Ok = 'gestart'; Run = { param($n) Start-GameServer -Name $n -ErrorAction Stop } }
        stop   = @{ Ok = 'gestopt'; Run = { param($n) Stop-GameServer -Name $n -ErrorAction Stop } }
        save   = @{ Ok = 'opgeslagen'; Run = { param($n) Save-GameServer -Name $n } }
        backup = @{ Ok = 'geback-upt'; Run = { param($n) Backup-GameServer -Name $n | Out-Null } }
    }
    foreach ($a in $actions.Keys) {
        Add-PodeRoute -Method Post -Path "/servers/:name/$a" -Authentication Login -ArgumentList $actions[$a] -ScriptBlock {
            param($action)
            Initialize-GsmWebRequest
            $name = $WebEvent.Parameters['name']
            $run = [scriptblock]::Create($action.Run.ToString())
            Invoke-GsmWebAction -Success "Server '$name' $($action.Ok)." -ScriptBlock { & $run $name } | Out-Null
            $back = if ($WebEvent.Request.Headers['Referer'] -match '/servers/[^/]+$') { "/servers/$([uri]::EscapeDataString($name))" } else { '/' }
            Move-PodeResponseUrl -Url $back
        }
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/console' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $cmd = "$($WebEvent.Data['command'])"
        try {
            $answer = Send-GameServerCommand -Name $name -Command $cmd
            Add-PodeFlashMessage -Name 'console' -Message "> $cmd`n$answer"
        }
        catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message }
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))"
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/restore' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $backup = "$($WebEvent.Data['backup'])"
        Invoke-GsmWebAction -Success "Server '$name' hersteld naar $backup (er is eerst een veiligheidsback-up gemaakt)." -ScriptBlock {
            Restore-GameServer -Name $name -Backup $backup -Confirm:$false | Out-Null
        } | Out-Null
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))"
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/remove' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $keep = "$($WebEvent.Data['keepData'])" -eq '1'
        $removeBackups = "$($WebEvent.Data['removeBackups'])" -eq '1'
        Invoke-GsmWebAction -Success "Server '$name' verwijderd." -ScriptBlock {
            Remove-GameServer -Name $name -KeepData:$keep -RemoveBackups:$removeBackups -Confirm:$false
        } | Out-Null
        Move-PodeResponseUrl -Url '/'
    }

    # --- Hosts -------------------------------------------------------------------------
    Add-PodeRoute -Method Get -Path '/hosts' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $status = @{}; foreach ($t in @(Test-GsmHost)) { $status[$t.Host] = $t }
        $res = @{}; foreach ($r in @(Get-GsmHostResource -WarningAction SilentlyContinue)) { $res[$r.Host] = $r }
        $rows = foreach ($h in @(Get-GsmHost)) {
            $t = $status[$h.Name]; $r = $res[$h.Name]
            $online = if ($t -and $t.Online) { "<span class=`"badge ok`">Online</span> Docker $(E $t.DockerVersion)" } else { "<span class=`"badge bad`">Offline</span> <span class=`"hint bad`">$(E $t.Error)</span>" }
            $resText = if ($r) { "$(E $r.FreeMemoryGB) GB RAM vrij &middot; $(E $r.CpuCores) cores &middot; $(E $r.FreeDiskGB) GB schijf vrij" } else { '-' }
            $remove = Get-GsmButtonHtml -Action "/hosts/$([uri]::EscapeDataString($h.Name))/remove" -Label 'Verwijderen' -Class 'danger' -ConfirmText "Host $($h.Name) verwijderen?"
            "<tr><td data-label=`"Naam`">$(E $h.Name)</td><td data-label=`"Adres`">$(E $h.Address)</td><td data-label=`"Verbinding`">$(E $h.Transport)</td><td data-label=`"Status`">$online</td><td data-label=`"Vrij`">$resText</td><td>$remove</td></tr>"
        }
        $body = @"
<section><table class="cards"><thead><tr><th>Naam</th><th>Adres</th><th>Verbinding</th><th>Status</th><th>Vrije resources</th><th></th></tr></thead><tbody>$($rows -join '')</tbody></table></section>
<section><h2>Host toevoegen</h2><form method="post" action="/hosts">$(Get-GsmCsrfFieldHtml)<div class="grid">
<div><label for="hname">Naam</label><input id="hname" name="name" required></div>
<div><label for="address">Adres</label><input id="address" name="address" required placeholder="192.168.1.20"></div>
<div><label for="transport">Verbinding</label><select id="transport" name="transport"><option>SSH</option><option>WinRM</option><option>Local</option></select></div>
<div><label for="huser">Gebruiker (SSH)</label><input id="huser" name="user"></div>
<div><label for="hport">SSH-poort (optioneel)</label><input id="hport" name="port" type="number" min="1" max="65535"></div>
<div><label for="keyfile">Sleutelbestand (optioneel)</label><input id="keyfile" name="keyFile"></div>
</div><p><button class="primary">Toevoegen</button></p></form></section>
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Hosts' -Body $body -Active '/hosts')
    }

    Add-PodeRoute -Method Post -Path '/hosts' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $d = $WebEvent.Data
        $params = @{ Name = "$($d['name'])"; Address = "$($d['address'])"; Transport = "$($d['transport'])"; User = "$($d['user'])"; KeyFile = "$($d['keyFile'])" }
        if ("$($d['port'])") { $params.Port = [int]$d['port'] }
        Invoke-GsmWebAction -Success "Host '$($params.Name)' toegevoegd." -ScriptBlock { Add-GsmHost @params } | Out-Null
        Move-PodeResponseUrl -Url '/hosts'
    }

    Add-PodeRoute -Method Post -Path '/hosts/:name/remove' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        Invoke-GsmWebAction -Success "Host '$name' verwijderd." -ScriptBlock { Remove-GsmHost -Name $name -Confirm:$false } | Out-Null
        Move-PodeResponseUrl -Url '/hosts'
    }

    # --- Logs & reports --------------------------------------------------------------------
    Add-PodeRoute -Method Get -Path '/logs' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $q = $WebEvent.Query
        $days = [math]::Min(30, [math]::Max(1, [int]"0$($q['days'])"))
        $filter = @{ Since = (Get-Date).Date.AddDays(1 - $days); First = 300 }
        if ($q['level'] -in 'DEBUG', 'INFO', 'WARNING', 'ERROR') { $filter.Level = $q['level'] }
        if ($q['host']) { $filter.HostName = "$($q['host'])" }
        if ($q['server']) { $filter.Server = "$($q['server'])" }
        $rows = foreach ($l in @(Get-GsmLog @filter)) {
            "<tr class=`"$(Get-GsmLevelClass $l.level)`"><td class=`"time`" data-label=`"Tijd`">$(E ([datetime]$l.timestamp).ToString('dd/MM HH:mm:ss'))</td><td data-label=`"Niveau`">$(E $l.level)</td><td data-label=`"Gebruiker`">$(E $l.user)</td><td data-label=`"Host`">$(E $l.host)</td><td data-label=`"Server`">$(E $l.server)</td><td data-label=`"Actie`">$(E $l.action)</td><td data-label=`"Resultaat`">$(E $l.result)</td><td data-label=`"Bericht`">$(E $l.message)</td></tr>"
        }
        if (-not $rows) { $rows = '<tr><td colspan="8" class="muted">Geen logregels voor deze filter.</td></tr>' }
        $levels = ('', 'DEBUG', 'INFO', 'WARNING', 'ERROR' | ForEach-Object { $sel = if ($_ -eq $q['level']) { ' selected' } else { '' }; "<option value=`"$_`"$sel>$(if ($_) { "$_ en hoger" } else { 'Alle' })</option>" }) -join ''
        $body = @"
<section><form method="get" action="/logs" class="grid">
<div><label for="level">Niveau</label><select id="level" name="level">$levels</select></div>
<div><label for="lhost">Host</label><input id="lhost" name="host" value="$(E $q['host'])"></div>
<div><label for="lserver">Server</label><input id="lserver" name="server" value="$(E $q['server'])"></div>
<div><label for="days">Dagen</label><input id="days" name="days" type="number" min="1" max="30" value="$days"></div>
<div><label>&nbsp;</label><button>Filteren</button></div></form></section>
<section><table class="cards"><thead><tr><th>Tijd</th><th>Niveau</th><th>Gebruiker</th><th>Host</th><th>Server</th><th>Actie</th><th>Resultaat</th><th>Bericht</th></tr></thead><tbody>$($rows -join '')</tbody></table></section>
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Logs' -Body $body -Active '/logs')
    }

    Add-PodeRoute -Method Get -Path '/reports' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $rows = foreach ($r in @(Get-GsmReport)) {
            $d = $r.Date.ToString('yyyy-MM-dd')
            "<tr><td>$d</td><td>$(E $r.Host)</td><td><a href=`"/reports/$([uri]::EscapeDataString($r.Host))/$d`">Bekijken</a></td></tr>"
        }
        if (-not $rows) { $rows = '<tr><td colspan="3" class="muted">Nog geen rapporten. Ze worden elke dag automatisch gemaakt.</td></tr>' }
        $body = "<section>$(Get-GsmButtonHtml -Action '/reports' -Label 'Rapport van vandaag maken' -Class 'primary')</section><section><table><thead><tr><th>Datum</th><th>Host</th><th></th></tr></thead><tbody>$($rows -join '')</tbody></table></section>"
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Rapporten' -Body $body -Active '/reports')
    }

    Add-PodeRoute -Method Post -Path '/reports' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        Invoke-GsmWebAction -Success 'Rapporten van vandaag gemaakt.' -ScriptBlock { New-GsmReport | Out-Null } | Out-Null
        Move-PodeResponseUrl -Url '/reports'
    }

    Add-PodeRoute -Method Get -Path '/reports/:host/:date' -Authentication Login -ScriptBlock {
        $h = $WebEvent.Parameters['host']; $d = $WebEvent.Parameters['date']
        $report = Get-GsmReport -HostName $h | Where-Object { $_.Date.ToString('yyyy-MM-dd') -eq $d } | Select-Object -First 1
        if (-not $report) { Set-PodeResponseStatus -Code 404; return }
        Write-PodeHtmlResponse -Value (Get-Content -Path $report.Path -Raw)
    }
}
