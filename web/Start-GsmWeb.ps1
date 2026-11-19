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
.PARAMETER Https
    Serve over HTTPS, with a self-signed certificate unless -CertificateFile (.pfx or .pem) is
    given. Use this whenever other devices connect: over plain HTTP the login password travels
    readable through the network. Also settable in settings.json (Web.Https, Web.CertificateFile).
.EXAMPLE
    Set-GsmWebUser -UserName kainy -Password (Read-Host -AsSecureString 'Wachtwoord')
    ./web/Start-GsmWeb.ps1                 # http://localhost:8080 (only this computer)
    ./web/Start-GsmWeb.ps1 -Address 0.0.0.0 -Https   # https://<ip>:8080 from other devices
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
    [switch]$Https,
    [string]$CertificateFile,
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
if (-not $Https) { $Https = [bool]$settings.Web.Https }
if (-not $CertificateFile) { $CertificateFile = "$($settings.Web.CertificateFile)" }
if ($CertificateFile -and -not (Test-Path $CertificateFile)) { throw "Certificaat '$CertificateFile' niet gevonden." }
$interval = [math]::Max(10, [int]$settings.HealthCheckIntervalSeconds)
if (-not $Https -and $Address -notin 'localhost', '127.0.0.1', '::1') {
    Write-Warning "De webinterface is bereikbaar vanaf andere apparaten via HTTP: wachtwoorden gaan leesbaar over het netwerk. Start met -Https."
}

# Session secret: generated once, kept in the config folder (outside the repository, owner-only).
$secret = Get-GsmWebSecret

Start-PodeServer -Threads 4 -RootPath $PSScriptRoot -ScriptBlock {
    if ($Https -and $CertificateFile) { Add-PodeEndpoint -Address $Address -Port $Port -Protocol Https -Certificate $CertificateFile }
    elseif ($Https) { Add-PodeEndpoint -Address $Address -Port $Port -Protocol Https -SelfSigned }
    else { Add-PodeEndpoint -Address $Address -Port $Port -Protocol Http }
    New-PodeLoggingMethod -Terminal | Enable-PodeErrorLogging

    Import-PodeModule -Path $modulePath
    Import-PodeModule -Path $webModulePath

    # HttpOnly: scripts cannot read the session cookie. Secure (HTTPS only): never sent over plain HTTP.
    Enable-PodeSessionMiddleware -Secret $secret -Duration 7200 -Extend -HttpOnly -Secure:$Https
    Enable-PodeCsrfMiddleware

    New-PodeAuthScheme -Form | Add-PodeAuth -Name 'Login' -FailureUrl '/login' -SuccessUrl '/' -ScriptBlock {
        param($username, $password)
        $secure = ConvertTo-SecureString -String "$password" -AsPlainText -Force
        if (Test-GsmWebCredential -UserName $username -Password $secure) {
            return @{ User = @{ Name = $username } }
        }
        $locked = Get-GsmWebLoginLockout -UserName "$username"
        if ($locked) { return @{ Message = "Te veel mislukte pogingen. Probeer opnieuw over $locked minuten." } }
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
            $tok = if ($_.LoginTokenFile) { '1' } else { '0' }
            $port = @($_.Ports)[0]
            $ver = if ($_.PSObject.Properties['Version'] -and $_.Version -and $_.Version.Method -eq 'Env') { '1' } else { '0' }
            $wl = if ($_.PSObject.Properties['Whitelist'] -and $_.Whitelist) { '1' } else { '0' }
            "<option value=`"$(E $_.Id)`" data-password=`"$pw`" data-token=`"$tok`" data-version=`"$ver`" data-whitelist=`"$wl`" data-port=`"$(E $port.DefaultHostPort)/$(E $port.Protocol)`">$(E $_.DisplayName)</option>"
        }) -join ''
        $hosts = (Get-GsmHost | ForEach-Object { "<option value=`"$(E $_.Name)`">$(E $_.Name) ($(E $_.Address))</option>" }) -join ''
        $body = @"
<section><form method="post" action="/servers">$(Get-GsmCsrfFieldHtml)
<div class="grid">
<div><label for="name">Naam</label><input id="name" name="name" required pattern="[a-z0-9][a-z0-9-]{1,30}" placeholder="survival">
<div class="hint">Kleine letters, cijfers en '-'</div></div>
<div><label for="game">Game</label><select id="game" name="game">$games</select></div>
<div><label for="host">Host</label><select id="host" name="host">$hosts</select></div>
<div id="versionField"><label for="gameVersion">Versie (leeg = nieuwste)</label><input id="gameVersion" name="gameVersion" placeholder="bv. 1.21.4" pattern="[A-Za-z0-9][A-Za-z0-9._+-]{0,39}">
<div class="hint">De server blijft op deze versie, ook na een herstart. Bijwerken kan later.</div></div>
<div><label for="memory">Geheugen (GB, leeg = minimum)</label><input id="memory" name="memory" type="number" min="1" max="256"></div>
<div><label for="port">Poort (leeg = automatisch)</label><input id="port" name="port" type="number" min="1" max="65535">
<div class="hint" id="portHint"></div></div>
<div id="passwordField"><label for="password">Wachtwoord (optioneel)</label><input id="password" name="password" type="password" autocomplete="new-password">
<div class="hint">Spelers hebben dit nodig om te verbinden.</div></div>
<div id="whitelistField"><label for="whitelist">Whitelist (optioneel)</label><input id="whitelist" name="whitelist" placeholder="Steve, Alex" autocomplete="off" spellcheck="false">
<div class="hint">Minecraft-namen van de spelers die mogen verbinden, gescheiden door komma's. Zo komt niemand anders binnen (Minecraft heeft geen serverwachtwoord).</div></div>
<div id="tokenField"><label for="loginToken">Steam login token (GSLT)</label><input id="loginToken" name="loginToken" type="password" autocomplete="off" spellcheck="false">
<div class="hint">Nodig om over het internet te spelen. <a href="https://steamcommunity.com/dev/managegameservers" target="_blank" rel="noopener">Maak er een</a> met App ID <b>304930</b> &middot; <a href="/help/gslt">Uitleg</a></div></div>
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
  const tok = o.dataset.token === '1';
  document.getElementById('tokenField').style.display = tok ? '' : 'none';
  if (!tok) document.getElementById('loginToken').value = '';
  const wl = o.dataset.whitelist === '1';
  document.getElementById('whitelistField').style.display = wl ? '' : 'none';
  if (!wl) document.getElementById('whitelist').value = '';
  const ver = o.dataset.version === '1';
  document.getElementById('versionField').style.display = ver ? '' : 'none';
  if (!ver) document.getElementById('gameVersion').value = '';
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
        if ("$($d['gameVersion'])".Trim()) { $params.GameVersion = "$($d['gameVersion'])".Trim() }
        $players = @("$($d['whitelist'])" -split '[\s,;]+' | Where-Object { $_ })
        if ($players) { $params.Whitelist = $players }
        if ("$($d['port'])") { $params.Port = @{ game = [int]$d['port'] } }
        if ("$($d['password'])") { $params.Password = ConvertTo-SecureString -String "$($d['password'])" -AsPlainText -Force }
        if ("$($d['loginToken'])".Trim()) { $params.LoginToken = ConvertTo-SecureString -String "$($d['loginToken'])".Trim() -AsPlainText -Force }
        $created = Invoke-GsmWebAction -Success "Server '$($params.Name)' is aangemaakt en gestart." -ScriptBlock { New-GameServer @params }
        if ($created) { Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($params.Name))" } else { Move-PodeResponseUrl -Url '/servers/new' }
    }

    Add-PodeRoute -Method Get -Path '/servers/:name' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        try { $live = Get-GsmServerLiveHtml -Name $name } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message; Move-PodeResponseUrl -Url '/'; return }
        $n = [uri]::EscapeDataString($name)
        $gp = $live.Profile
        $tokenForm = ''
        if ($gp.PSObject.Properties['LoginTokenFile'] -and $gp.LoginTokenFile) {
            $clear = if ($live.Join.LoginTokenSet) { " <button name=`"clear`" value=`"1`" formnovalidate class=`"danger`" data-busy=`"Verwijderen...`">Token verwijderen</button>" } else { '' }
            $tokenForm = @"
<h3>Steam login token (GSLT) instellen</h3>
<form method="post" action="/servers/$n/logintoken">$(Get-GsmCsrfFieldHtml)
<input name="loginToken" type="password" autocomplete="off" spellcheck="false" placeholder="Plak hier de token" required>
<button class="primary" data-busy="Instellen en herstarten...">Instellen en herstarten</button>$clear
<div class="hint">Maak een token op <a href="https://steamcommunity.com/dev/managegameservers" target="_blank" rel="noopener">steamcommunity.com/dev/managegameservers</a> met App ID <b>304930</b>. <a href="/help/gslt">Stap-voor-stap uitleg</a></div>
</form>
"@
        }
        $joinHtml = "<section id=`"join`"><h2>Verbinden</h2>$($live.JoinInfo)$tokenForm</section>"
        if ($gp.PSObject.Properties['Whitelist'] -and $gp.Whitelist) { $joinHtml += Get-GsmWhitelistHtml -Name $name }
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
$($live.Status)
$joinHtml
<section><h2>Console</h2>
<form method="post" action="/servers/$n/console">$(Get-GsmCsrfFieldHtml)<label for="command">Commando</label>
<input id="command" name="command" placeholder="say Hallo iedereen" required> <button data-busy="Versturen...">Versturen</button></form></section>
<section><h2>Back-ups</h2><table class="cards"><thead><tr><th>Gemaakt</th><th>Soort</th><th>Grootte</th><th></th></tr></thead><tbody>$($brows -join '')</tbody></table></section>
<section><h2>Recente logs</h2><table class="cards"><tbody>$($lrows -join '')</tbody></table><p><a href="/logs?server=$n">Alle logs van deze server</a></p></section>
<section><h2>Onderhoud</h2>
<p>$(Get-GsmButtonHtml -Action "/servers/$n/update" -Label 'Bijwerken naar de nieuwste versie' -Busy 'Back-up en bijwerken...' -ConfirmText "Server $name bijwerken? Eerst wordt een back-up gemaakt; als de server daarna niet start, wordt alles teruggezet.")
$(Get-GsmButtonHtml -Action "/servers/$n/repair" -Label 'Container opnieuw aanmaken' -Busy 'Opnieuw aanmaken...' -ConfirmText "Container van $name opnieuw aanmaken? De wereld blijft behouden.")</p>
<p class="hint">Bijwerken maakt eerst een back-up en zet alles terug als de server daarna niet start. Unturned downloadt de update via Steam; dat kan lang duren.
Opnieuw aanmaken helpt als de container ontbreekt, of zet de versie vast van een server van voor deze functie.</p></section>
<section><h2>Verwijderen</h2>
<form method="post" action="/servers/$n/remove" onsubmit="return confirm('Server $(E $name) verwijderen?')">$(Get-GsmCsrfFieldHtml)
<label><input type="checkbox" name="keepData" value="1" checked> Wereld-data behouden</label>
<label><input type="checkbox" name="removeBackups" value="1"> Ook de back-ups verwijderen</label>
<label><input type="checkbox" name="force" value="1"> Ook als de host niet meer bereikbaar is (container en data blijven dan op die host staan)</label>
<p><button class="danger" data-busy="Verwijderen...">Server verwijderen</button></p></form></section>
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title "Server $name" -Body $body -LiveUrl "/servers/$n/live")
    }

    # Only the parts of the server page that refresh by themselves (no backups list, no logs).
    Add-PodeRoute -Method Get -Path '/servers/:name/live' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        try { $live = Get-GsmServerLiveHtml -Name $WebEvent.Parameters['name'] }
        catch { Set-PodeResponseStatus -Code 404; return }
        Write-PodeHtmlResponse -Value "<!doctype html><html><body>$($live.Status)$($live.JoinInfo)</body></html>"
    }

    # One route per action; each only calls the matching cmdlet.
    $actions = @{
        start  = @{ Ok = 'gestart'; Run = { param($n) Start-GameServer -Name $n -ErrorAction Stop } }
        stop   = @{ Ok = 'gestopt'; Run = { param($n) Stop-GameServer -Name $n -ErrorAction Stop } }
        save   = @{ Ok = 'opgeslagen'; Run = { param($n) Save-GameServer -Name $n } }
        backup = @{ Ok = 'geback-upt'; Run = { param($n) Backup-GameServer -Name $n | Out-Null } }
        repair = @{ Ok = 'hersteld (container opnieuw aangemaakt)'; Run = { param($n) Repair-GameServer -Name $n -Confirm:$false | Out-Null } }
        update = @{ Ok = 'bijgewerkt'; Run = { param($n) Update-GameServer -Name $n -Confirm:$false | Out-Null } }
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

    # Whitelist: each route only calls the matching cmdlet.
    Add-PodeRoute -Method Post -Path '/servers/:name/whitelist/:action' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $player = "$(if ($WebEvent.Data['player']) { $WebEvent.Data['player'] } else { $WebEvent.Query['player'] })".Trim()
        switch ($WebEvent.Parameters['action']) {
            'add' {
                $r = Invoke-GsmWebAction -Success "'$player' staat op de whitelist van '$name'." -ScriptBlock { Add-GameServerWhitelistPlayer -Name $name -Player $player }
            }
            'remove' {
                $r = Invoke-GsmWebAction -Success "'$player' is van de whitelist van '$name' gehaald." -ScriptBlock { Remove-GameServerWhitelistPlayer -Name $name -Player $player }
            }
            'on' { $r = Invoke-GsmWebAction -Success "Whitelist van '$name' staat aan." -ScriptBlock { Enable-GameServerWhitelist -Name $name } }
            'off' { $r = Invoke-GsmWebAction -Success "Whitelist van '$name' staat uit." -ScriptBlock { Disable-GameServerWhitelist -Name $name } }
            default { Set-PodeResponseStatus -Code 404; return }
        }
        if ($r -and $r.State -eq 'Queued') { Add-PodeFlashMessage -Name 'info' -Message 'De server is nog niet klaar: de wijziging gebeurt zodra hij draait.' }
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#whitelist"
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
        $force = "$($WebEvent.Data['force'])" -eq '1'
        Invoke-GsmWebAction -Success "Server '$name' verwijderd." -ScriptBlock {
            Remove-GameServer -Name $name -KeepData:$keep -RemoveBackups:$removeBackups -Force:$force -Confirm:$false
        } | Out-Null
        Move-PodeResponseUrl -Url '/'
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/logintoken' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        if ("$($WebEvent.Data['clear'])" -eq '1') {
            Invoke-GsmWebAction -Success "Steam login token van '$name' verwijderd; de server is herstart." -ScriptBlock {
                Set-GameServerLoginToken -Name $name -Clear -Restart -Confirm:$false -WarningAction SilentlyContinue
            } | Out-Null
        }
        else {
            $token = ConvertTo-SecureString -String "$($WebEvent.Data['loginToken'])".Trim() -AsPlainText -Force
            Invoke-GsmWebAction -Success "Steam login token van '$name' ingesteld; de server is herstart. Kijk hieronder of de Server Code verschijnt." -ScriptBlock {
                Set-GameServerLoginToken -Name $name -LoginToken $token -Restart -Confirm:$false -WarningAction SilentlyContinue
            } | Out-Null
        }
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))"
    }

    Add-PodeRoute -Method Get -Path '/help/gslt' -Authentication Login -ScriptBlock {
        $body = @"
<section>
<p>Een <b>Steam Game Server Login Token (GSLT)</b> laat je Unturned-server inloggen bij Steam. Zonder token kunnen alleen spelers in
hetzelfde netwerk verbinden; met token kunnen vrienden overal verbinden met de <b>Server Code</b>, zonder port forwarding.
Elke server heeft een eigen token nodig, en de token hoort bij <b>jouw</b> Steam-account.</p>
<ol>
<li>Ga naar <a href="https://steamcommunity.com/dev/managegameservers" target="_blank" rel="noopener">steamcommunity.com/dev/managegameservers</a> en meld je aan met je Steam-account.</li>
<li>Vul bij <b>App ID</b> <code>304930</code> in. Dat is Unturned zelf, <b>niet</b> 1110390 (de dedicated-server-app).</li>
<li>Vul bij <b>Memo</b> iets herkenbaars in, bijvoorbeeld de naam van je server.</li>
<li>Klik op <b>Create</b>. In de tabel verschijnt een <b>Login Token</b> van 32 tekens: kopieer die.</li>
<li>Plak de token in deze webinterface: bij <b>Nieuwe server</b>, of later op de pagina van de server onder <b>Verbinden</b>.
De server herstart en toont daarna een vaste Server Code.</li>
</ol>
<h3>Goed om te weten</h3>
<ul>
<li>Steam maakt alleen tokens voor accounts die niet beperkt (limited) zijn en in orde zijn; zie de voorwaarden op dezelfde pagina.</li>
<li>Houd de token geheim: iemand met jouw token kan een server op jouw naam draaien. Uitgelekt? Klik op die pagina op <b>Regenerate</b> en stel de nieuwe in.</li>
<li>Een verkeerde token blokkeert de server volledig (hij blijft op Steam wachten). De pagina van de server toont dan <span class="bad">Ongeldig</span>; stel een juiste in of verwijder hem.</li>
<li>Vrienden verbinden in Unturned via <b>Play &rarr; Connect</b> en vullen de Server Code in. In hetzelfde netwerk kan het ook met het IP-adres en de poort.</li>
</ul>
<p><a href="https://docs.smartlydressedgames.com/en/stable/servers/game-server-login-tokens.html" target="_blank" rel="noopener">Officiele uitleg van Unturned</a></p>
</section>
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Steam login token (GSLT)' -Body $body)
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
