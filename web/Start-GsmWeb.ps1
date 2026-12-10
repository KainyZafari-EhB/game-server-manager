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
    Serve over HTTPS. Without -CertificatePath a self-signed certificate is generated (the browser
    warns once). Use this whenever the interface is reachable from other devices: over plain HTTP
    passwords and session cookies cross the network readable for anyone on it.
    Can also be turned on for good in settings.json: Web.Https = true.
.PARAMETER CertificatePath
    Certificate file (.pfx, or .pem/.crt together with -CertificateKeyPath).
.EXAMPLE
    Set-GsmWebUser -UserName kainy -Password (Read-Host -AsSecureString 'Wachtwoord')
    ./web/Start-GsmWeb.ps1                 # http://localhost:8765
    ./web/Start-GsmWeb.ps1 -Address 0.0.0.0 -Https   # https://<this pc>:8765 from other devices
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
    [string]$CertificatePath,
    [string]$CertificateKeyPath,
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
$webSettings = $settings.Web
if (-not $CertificatePath -and $webSettings['CertificatePath']) { $CertificatePath = $webSettings.CertificatePath }
if (-not $CertificateKeyPath -and $webSettings['CertificateKeyPath']) { $CertificateKeyPath = $webSettings.CertificateKeyPath }
$useHttps = $Https -or [bool]$webSettings['Https'] -or [bool]$CertificatePath

$endpoint = @{ Address = $Address; Port = $Port; Protocol = 'Http' }
if ($useHttps) {
    $endpoint.Protocol = 'Https'
    if ($CertificatePath) {
        $endpoint.Certificate = $CertificatePath
        if ($CertificateKeyPath) { $endpoint.CertificateKey = $CertificateKeyPath }
    }
    else { $endpoint.SelfSigned = $true }
}
elseif ($Address -notin 'localhost', '127.0.0.1', '::1') {
    Write-Warning "De webinterface is bereikbaar op $Address via gewone HTTP: wachtwoorden gaan onversleuteld over het netwerk. Start met -Https."
}

# Stop with a clear message when another program already uses the port (also on IPv6 only).
Import-Module $webModulePath -Force
$busy = @(Get-GsmPortUser -Port $Port)
if ($busy.Count) {
    throw "Poort $Port is al in gebruik door een ander programma (op $($busy -join ' en ')). " +
          "Kies een andere poort, bv. ./web/Start-GsmWeb.ps1 -Port $($Port + 1), of pas Web.Port aan in $(Join-Path (Initialize-GsmConfig) 'settings.json')."
}

# Session secret: generated once, kept in the config folder (outside the repository).
$secretFile = Join-Path (Initialize-GsmConfig) 'web-secret.txt'
if (-not (Test-Path $secretFile)) {
    [Convert]::ToBase64String([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)) | Set-Content -Path $secretFile
}
$secret = (Get-Content -Path $secretFile -Raw).Trim()

Start-PodeServer -Threads 4 -RootPath $PSScriptRoot -ScriptBlock {
    Add-PodeEndpoint @endpoint
    New-PodeLoggingMethod -Terminal | Enable-PodeErrorLogging

    Import-PodeModule -Path $modulePath
    Import-PodeModule -Path $webModulePath

    # HttpOnly: scripts on the page cannot read the session cookie. Secure: only sent over HTTPS.
    Enable-PodeSessionMiddleware -Secret $secret -Duration 7200 -Extend -HttpOnly -Secure:$useHttps
    Enable-PodeCsrfMiddleware

    # Brute-force protection: at most 10 login attempts per minute per IP address (then HTTP 429).
    Add-PodeLimitRateRule -Name 'login' -Limit 10 -Duration 60000 -Component @(
        New-PodeLimitIPComponent
        New-PodeLimitRouteComponent -Path '/login'
        New-PodeLimitMethodComponent -Method Post
    )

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
        $events = @(Get-GsmLog -Since (Get-Date).AddDays(-1) | Where-Object { $_.level -in 'WARNING', 'ERROR' } | Select-Object -First 5)
        $body = Get-GsmHomeHtml -Servers $servers -GameNames (Get-GsmGameNameMap) -Events $events
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Start' -Body $body -Active '/')
    }

    Add-PodeRoute -Method Get -Path '/servers' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $servers = @()
        try { $servers = @(Get-GameServer) } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message }
        $gameNames = Get-GsmGameNameMap
        $rows = foreach ($s in $servers) {
            $n = [uri]::EscapeDataString($s.Name)
            $game = if ($gameNames.ContainsKey($s.Game)) { $gameNames[$s.Game] } else { $s.Game }
            $err = if ($s.Error) { "<div class=`"hint bad`">$(E $s.Error)</div>" } else { '' }
            $players = if ($s.Players) { "<div class=`"hint`">$(E $s.Players) spelers</div>" } else { '' }
            "<tr><td data-label=`"Naam`"><a href=`"/servers/$n`">$(E $s.Name)</a></td><td data-label=`"Game`">$(E $game)</td><td data-label=`"Host`">$(E $s.Host)</td>" +
            "<td data-label=`"Status`">$(Get-GsmBadgeHtml $s.Status)$players$err</td><td data-label=`"Poorten`">$(E $s.Ports)</td><td>$(Get-GsmServerActionHtml -Name $s.Name -Status $s.Status)</td></tr>"
        }
        if (-not $rows) { $rows = '<tr><td colspan="6" class="muted">Je hebt nog geen servers. Klik op <b>Nieuwe server</b> om je eerste server te maken.</td></tr>' }
        $body = "<div class=`"toolbar`"><p class=`"lead`">Hier zie je al je gameservers. Klik op een naam voor de details en om te zien hoe spelers verbinden.</p><a class=`"button primary`" href=`"/servers/new`">+ Nieuwe server</a></div>" +
            "<section id=`"servers`" data-live><table class=`"cards`"><thead><tr><th>Naam</th><th>Game</th><th>Host</th><th>Status</th><th>Poorten</th><th></th></tr></thead><tbody>$($rows -join '')</tbody></table>" +
            "<p class=`"hint`">Wordt elke 15 seconden vanzelf bijgewerkt.</p></section>"
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Servers' -Body $body -Active '/servers')
    }

    Add-PodeRoute -Method Get -Path '/servers/new' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        # Step 1: one clickable card per game. The data-* attributes tell the script which
        # fields this game needs (password, Steam token) and its default port.
        $first = $true
        $games = (Get-GameProfile | ForEach-Object {
            $pw = if ($_.PasswordFile -or $_.PasswordEnv) { '1' } else { '0' }
            $tok = if ($_.LoginTokenFile) { '1' } else { '0' }
            $cht = if ($_.PSObject.Properties['CheatsFile'] -and $_.CheatsFile) { '1' } else { '0' }
            $port = @($_.Ports)[0]
            $checked = if ($first) { ' checked' } else { '' }; $first = $false
            # Own profiles may leave out the texts.
            $join = if ($_.PSObject.Properties['JoinHint']) { $_.JoinHint } else { '' }
            $desc = if ($_.PSObject.Properties['Description']) { $_.Description } else { '' }
            $mem = if ($_.MinResources) { "Minstens $(E $_.MinResources.MemoryGB) GB geheugen &middot; $(E $_.MinResources.DiskGB) GB schijfruimte" } else { '' }
            @"
<label class="choice"><input type="radio" name="game" value="$(E $_.Id)"$checked data-name="$(E $_.DisplayName)" data-password="$pw" data-token="$tok" data-cheats="$cht" data-port="$(E $port.DefaultHostPort)/$(E $port.Protocol)" data-join="$(E $join)">
<span class="choice-title">$(E $_.DisplayName)</span><span class="hint">$(E $desc)</span><span class="hint">$mem</span></label>
"@
        }) -join ''
        # Only ask "which computer" when there is a choice.
        $hostList = @(Get-GsmHost)
        if ($hostList.Count -le 1) {
            $h0 = $hostList | Select-Object -First 1
            $hostHtml = "<input type=`"hidden`" name=`"host`" value=`"$(E $h0.Name)`"><p class=`"hint`">De server draait op <b>$(E $h0.Name)</b> ($(E $h0.Address)). Andere computers voeg je toe bij <a href=`"/hosts`">Hosts</a>.</p>"
        }
        else {
            $opts = ($hostList | ForEach-Object { "<option value=`"$(E $_.Name)`">$(E $_.Name) ($(E $_.Address))</option>" }) -join ''
            $hostHtml = "<label for=`"host`">Op welke computer draait de server?</label><select id=`"host`" name=`"host`">$opts</select><div class=`"hint`">Kies <b>local</b> voor deze computer. Hosts beheer je bij <a href=`"/hosts`">Hosts</a>.</div>"
        }
        $body = @"
<p class="lead">Maak in drie stappen een server. Alleen stap 1 en 2 zijn nodig; de rest heeft al een goede standaardwaarde.</p>
<form method="post" action="/servers" id="newServer">$(Get-GsmCsrfFieldHtml)

<section class="step"><h2><span class="num">1</span> Kies een game</h2>
<div class="choices">$games</div></section>

<section class="step"><h2><span class="num">2</span> Geef de server een naam</h2>
<label for="name">Naam</label>
<input id="name" name="name" required pattern="[a-z0-9][a-z0-9\-]{1,30}" placeholder="bijvoorbeeld: survival" autocomplete="off">
<div class="hint" id="nameCheck">Hiermee herken je de server in de lijst. Gebruik kleine letters, cijfers en streepjes, zoals <code>survival</code> of <code>vrienden-2</code>.</div>
$hostHtml</section>

<section class="step"><h2><span class="num">3</span> Spelinstellingen <span class="optional">optioneel</span></h2>
<div id="passwordField"><label for="password">Wachtwoord voor spelers</label>
<input id="password" name="password" type="password" autocomplete="new-password">
<div class="hint">Laat leeg als iedereen die de server kent mag meedoen.</div></div>
<p id="noPassword" class="hint">Deze game heeft geen serverwachtwoord: iedereen die het adres kent, kan verbinden.</p>
<div id="tokenField"><label for="loginToken">Steam login token (GSLT)</label>
<input id="loginToken" name="loginToken" type="password" autocomplete="off" spellcheck="false" placeholder="Plak hier de token (mag leeg)">
<div class="hint"><b>Zonder token</b> kunnen alleen spelers op hetzelfde netwerk (dezelfde wifi) verbinden.
<b>Met token</b> kunnen vrienden overal via internet meedoen. Een token maken is gratis en duurt ongeveer 5 minuten: <a href="/help/gslt" target="_blank">zo doe je dat</a>. Je kunt hem ook later nog instellen.</div></div>
<div id="cheatsField"><label><input type="checkbox" name="cheats" value="1" id="cheats"> Cheats aanzetten</label>
<div class="hint">Nodig om spelers via de knoppen items, voertuigen en ervaring te geven. Beheerders in het spel kunnen dan ook cheat-commando's gebruiken. Kan later nog aan of uit.</div></div>
</section>

<details class="advanced"><summary>Geavanceerde instellingen <span class="hint">(niet nodig: de standaardwaarden werken)</span></summary>
<div class="grid">
<div><label for="memory">Maximaal geheugen in GB (Minecraft)</label><input id="memory" name="memory" type="number" min="1" max="256" placeholder="4">
<div class="hint">Minecraft start klein en groeit tot dit maximum als het nodig is. Leeg: 4 GB. Andere games nemen zelf wat ze nodig hebben. Later te wijzigen.</div></div>
<div><label for="port">Poort</label><input id="port" name="port" type="number" min="1" max="65535" placeholder="automatisch">
<div class="hint" id="portHint"></div></div>
<div><label for="autosave">Automatisch opslaan, elke ... minuten</label><input id="autosave" name="autosave" type="number" min="0" value="15">
<div class="hint">0 = uit. Een save schrijft de wereld naar schijf.</div></div>
<div><label for="backupInterval">Automatische back-up, elke ... minuten</label><input id="backupInterval" name="backupInterval" type="number" min="0" value="360">
<div class="hint">360 = elke 6 uur, 0 = uit. Een back-up is een kopie waar je later naar terug kunt.</div></div>
<div><label for="retention">Aantal back-ups bewaren</label><input id="retention" name="retention" type="number" min="1" max="100" value="7">
<div class="hint">Oudere back-ups worden automatisch verwijderd.</div></div>
</div></details>

<section class="step"><h2><span class="num">&#10003;</span> Controleren en aanmaken</h2>
<p id="summary" class="summary"></p>
<p class="hint">Na het klikken:</p>
<ol class="hint"><li>wordt de game gedownload (de eerste keer duurt dat enkele minuten);</li>
<li>wordt de server gestart;</li>
<li>ga je naar de pagina van de server. Daar zie je wanneer hij klaar is en hoe spelers verbinden.</li></ol>
<p><button class="primary big" data-busy="Bezig met aanmaken...">Server aanmaken</button></p>
<div class="busy-note flash info">De server wordt ge&iuml;nstalleerd en gestart. Laat deze pagina open; je gaat vanzelf verder als het klaar is.</div>
</section>
</form>
<script>
// Show only the fields the chosen game needs, check the name while typing and keep the summary up to date.
const form = document.getElementById('newServer');
const nameInput = document.getElementById('name');
const nameCheck = document.getElementById('nameCheck');
const nameHelp = nameCheck.innerHTML;
function chosen() { return form.querySelector('input[name=game]:checked'); }
function show(id, on) { document.getElementById(id).style.display = on ? '' : 'none'; }
function update() {
  const g = chosen().dataset;
  show('passwordField', g.password === '1'); show('noPassword', g.password !== '1');
  if (g.password !== '1') document.getElementById('password').value = '';
  show('tokenField', g.token === '1');
  show('cheatsField', g.cheats === '1');
  if (g.cheats !== '1') document.getElementById('cheats').checked = false;
  if (g.token !== '1') document.getElementById('loginToken').value = '';
  document.getElementById('portHint').textContent = 'Leeg = ' + g.port + ', of de eerstvolgende vrije poort.';
  const n = nameInput.value;
  if (!n) { nameCheck.innerHTML = nameHelp; nameCheck.className = 'hint'; }
  else if (nameInput.checkValidity()) { nameCheck.textContent = 'Goede naam.'; nameCheck.className = 'hint ok'; }
  else { nameCheck.textContent = 'Nog niet goed: minstens 2 tekens, alleen kleine letters, cijfers en streepjes, en niet beginnen met een streepje.'; nameCheck.className = 'hint bad'; }
  const pw = document.getElementById('password').value ? 'met wachtwoord' : 'zonder wachtwoord';
  const tok = g.token === '1' ? (document.getElementById('loginToken').value.trim() ? ', te spelen via internet' : ', alleen op hetzelfde netwerk (geen token)') : '';
  const who = (g.password === '1' ? ', ' + pw : '') + (document.getElementById('cheats').checked ? ', met cheats' : '');
  document.getElementById('summary').textContent = n
    ? 'Je maakt een ' + g.name + '-server "' + n + '"' + who + tok + '. ' + g.join
    : 'Vul eerst bij stap 2 een naam in.';
}
form.addEventListener('input', update); form.addEventListener('change', update); update();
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
        if ("$($d['port'])") {
            # The port field sets the game's main (first) port, whatever the profile calls it.
            $mainPort = @((Get-GameProfile -Id $params.Game).Ports)[0].Name
            $params.Port = @{ $mainPort = [int]$d['port'] }
        }
        if ("$($d['password'])") { $params.Password = ConvertTo-SecureString -String "$($d['password'])" -AsPlainText -Force }
        if ("$($d['cheats'])" -eq '1') { $params.Cheats = $true }
        if ("$($d['loginToken'])".Trim()) { $params.LoginToken = ConvertTo-SecureString -String "$($d['loginToken'])".Trim() -AsPlainText -Force }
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
        $h = $null
        $health = try {
            $h = Test-GameServerHealth -Name $name
            if ($h.Ready -and $h.QueryOk -eq $false) { '<span class="warn">nee: de wereld is geladen, maar de server antwoordt niet op de Steam-query (zoals de serverlijst in het spel vraagt)</span>' }
            elseif ($h.Ready) { '<span class="ok">ja</span>' + $(if ($null -ne $h.Players) { " &middot; $(E $h.Players) speler(s) online" } else { '' }) }
            elseif ($h.Running) { 'nog niet, de server start op' } else { 'nee, de server staat uit' }
        } catch { "<span class=`"bad`">$(E $_.Exception.Message)</span>" }
        # "What now?": one sentence that tells the user the next step for the current state.
        $next = switch ($s.Status) {
            { $_ -in 'Running', 'Recovered' } {
                if ($h -and $h.Ready) { @('ok', 'De server is klaar. Geef je spelers de gegevens onder <b>Verbinden</b> hieronder.') }
                else { @('info', 'De server start op. Dit duurt meestal 1 tot 3 minuten (de eerste keer langer). Deze pagina werkt zichzelf bij; je hoeft niets te doen.') }
                break
            }
            'Stopped' { @('info', 'De server staat uit. Klik op <b>Start</b> om hem aan te zetten.'); break }
            { $_ -in 'Crashed', 'GaveUp' } { @('error', 'De server is door een fout gestopt. Kijk bij <b>Recente gebeurtenissen</b> onderaan wat er misging en klik daarna op <b>Start</b>.'); break }
            'Missing' { @('error', 'De container van deze server ontbreekt. Verwijder de server onderaan (de wereld kan bewaard blijven) en maak hem opnieuw aan.'); break }
            'Unknown' { @('warn', 'De computer waarop deze server draait is niet bereikbaar. Controleer of hij aanstaat, bij <a href="/hosts">Hosts</a>.'); break }
            default { $null }
        }
        $nextHtml = if ($next) { "<div class=`"next $($next[0])`"><b>Wat nu?</b> $($next[1])</div>" } else { '' }
        $join = try { Get-GameServerJoinInfo -Name $name } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message; $null }
        $joinHtml = ''
        if ($join) {
            $rows = @("<tr><th>Adres (zelfde netwerk)</th><td>$((@($join.Addresses) | ForEach-Object { "<code>$(E $_)</code>" }) -join ' ') <span class=`"hint`">$(E $join.Protocol.ToUpper())</span></td></tr>")
            if ($join.ServerCode) {
                $rows += "<tr><th>Server Code</th><td><code id=`"serverCode`">$(E $join.ServerCode)</code> <button type=`"button`" onclick=`"navigator.clipboard.writeText(document.getElementById('serverCode').textContent); this.textContent='Gekopieerd'`">Kopi&euml;ren</button><div class=`"hint`">In Unturned: Play &rarr; Connect &rarr; vul de code in bij &quot;Host or Server Code&quot;.</div></td></tr>"
            }
            $rows += "<tr><th>Wachtwoord</th><td>$(if ($join.PasswordRequired) { 'ja' } else { 'nee' })</td></tr>"
            $gp = Get-GameProfile -Id $s.Game
            if ($gp.PSObject.Properties['InternetGuide'] -and $gp.InternetGuide) {
                $rows += "<tr><th>Via internet</th><td>Vrienden die niet op jouw wifi zitten? <a href=`"/servers/$n/online`"><b>Stap-voor-stap uitleg</b></a> <span class=`"hint`">(met de gegevens van deze server ingevuld)</span></td></tr>"
            }
            if ($gp.LoginTokenFile) {
                $state = if ($join.LoginTokenValid -eq $false) { '<span class="badge bad">Ongeldig</span>' } elseif ($join.LoginTokenSet) { '<span class="badge ok">Ingesteld</span>' } else { '<span class="badge warn">Niet ingesteld</span>' }
                $rows += "<tr><th>Steam login token</th><td>$state</td></tr>"
            }
            # The step-by-step guide replaces the module's short (technical) internet hint.
            $hasGuide = $gp.PSObject.Properties['InternetGuide'] -and $gp.InternetGuide
            $notes = ($join.Notes | Where-Object { -not ($hasGuide -and $_ -like 'Over het internet:*') } | ForEach-Object {
                $cls = if ($_ -match 'ongeldig') { 'flash error' } elseif ($_ -match '^Geen Steam login') { 'flash warn' } else { 'hint' }
                # The module points to the repo guide; in the browser, link to the help page instead.
                $text = (E $_) -replace 'Zie docs/unturned-gslt\.md\.?', '<a href="/help/gslt">Zo maak je een token.</a>'
                "<div class=`"$cls`">$text</div>"
            }) -join ''
            $tokenForm = ''
            if ($gp.LoginTokenFile) {
                $clear = if ($join.LoginTokenSet) { " <button name=`"clear`" value=`"1`" formnovalidate class=`"danger`" data-busy=`"Verwijderen...`">Token verwijderen</button>" } else { '' }
                $tokenForm = @"
<h3>Steam login token (GSLT) instellen</h3>
<form method="post" action="/servers/$n/logintoken">$(Get-GsmCsrfFieldHtml)
<input name="loginToken" type="password" autocomplete="off" spellcheck="false" placeholder="Plak hier de token" required>
<button class="primary" data-busy="Instellen en herstarten...">Instellen en herstarten</button>$clear
<div class="hint">Maak een token op <a href="https://steamcommunity.com/dev/managegameservers" target="_blank" rel="noopener">steamcommunity.com/dev/managegameservers</a> met App ID <b>304930</b>. <a href="/help/gslt">Stap-voor-stap uitleg</a></div>
</form>
"@
            }
            $joinIntro = if ($gp.JoinHint) { "<p class=`"hint`">Zo komen spelers op je server. $(E $gp.JoinHint)</p>" } else { '' }
            $joinHtml = "<section id=`"join`"><h2>Verbinden</h2>$joinIntro<div id=`"joininfo`" data-live><table>$($rows -join '')</table>$notes</div>$tokenForm</section>"
        }
        # Ready-made actions ("Acties"), for games that have them (Unturned).
        $actionsHtml = ''
        $acts = @(try { Get-GameServerAction -Name $name } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message })
        if ($acts.Count) {
            $isRunning = $s.Status -in 'Running', 'Recovered'
            $catalogs = @{}
            foreach ($c in @($acts | ForEach-Object { $_.Fields } | Where-Object { $_.Type -eq 'catalog' } | ForEach-Object { $_.Catalog } | Select-Object -Unique)) {
                $list = @(try { Get-GameServerCatalog -Name $name -Catalog $c } catch { $null })
                if ($list.Count) { $catalogs[$c] = $list }
            }
            $answer = (@(Get-PodeFlashMessage -Name 'action') | Where-Object { $_ } | ForEach-Object { "<pre class=`"console`">$(E $_)</pre>" }) -join ''
            $answer += (@(Get-PodeFlashMessage -Name 'actionerror') | Where-Object { $_ } | ForEach-Object { "<div class=`"flash error`">$(E $_)</div>" }) -join ''
            $cheatsHtml = ''
            $gp2 = Get-GameProfile -Id $s.Game
            if ($gp2.PSObject.Properties['CheatsFile'] -and $gp2.CheatsFile) {
                $needing = (@($acts | Where-Object NeedsCheats | ForEach-Object { $_.Label }) -join ', ')
                # Get-GameServer doesn't carry the flag; the actions know whether cheats are on.
                $cheatsOn = -not @($acts | Where-Object { $_.NeedsCheats -and -not $_.Available }).Count
                $badge = if ($cheatsOn) { '<span class="badge ok">Aan</span>' } else { '<span class="badge warn">Uit</span>' }
                $btn = if ($cheatsOn) { "<button name=`"enable`" value=`"0`" data-busy=`"Uitzetten en herstarten...`">Cheats uitzetten</button>" }
                       else { "<button name=`"enable`" value=`"1`" class=`"primary`" data-busy=`"Aanzetten en herstarten...`">Cheats aanzetten</button>" }
                $restartNote = if ($isRunning) { ' De server herstart daarvoor (ongeveer 30 seconden).' } else { '' }
                $cheatsHtml = "<form method=`"post`" action=`"/servers/$n/cheats`" class=`"cheats`">$(Get-GsmCsrfFieldHtml)<span><b>Cheats</b> $badge</span>" +
                    "<span class=`"hint`">Nodig voor: $(E $needing).$restartNote</span>$btn</form>"
            }
            $notRunning = if (-not $isRunning) { '<div class="next info"><b>De server staat uit.</b> Start de server om de acties te gebruiken.</div>' } else { '' }
            $actionsHtml = "<section id=`"acties`"><h2>Acties</h2><p class=`"hint`">Snelle knoppen voor wat je vaak doet. Vul in, klik, en het antwoord van de server verschijnt hier. " +
                "Spelers vind je met <b>Wie is online?</b>; een deel van de naam is genoeg.</p>$answer$notRunning$cheatsHtml" +
                (Get-GsmActionHtml -Name $name -Actions $acts -Catalogs $catalogs -Running $isRunning) + '</section>'
        }
        # Whitelist ("Wie mag erop?"), for games that have one (Minecraft).
        $whitelistHtml = ''
        if ((Get-GameProfile -Id $s.Game).PSObject.Properties['Whitelist']) {
            $wl = try { Get-GameServerWhitelist -Name $name -WarningAction SilentlyContinue } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message; $null }
            if ($wl) { $whitelistHtml = Get-GsmWhitelistHtml -Name $name -Whitelist $wl -Running ($s.Status -in 'Running', 'Recovered') }
        }
        $backups = try { @(Get-GameServerBackup -Name $name) } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message; @() }
        $brows = foreach ($b in $backups) {
            $restore = "<form method=`"post`" action=`"/servers/$n/restore`" class=`"inline`" onsubmit=`"return confirm('De huidige wereld wordt vervangen door deze back-up. Doorgaan?')`">$(Get-GsmCsrfFieldHtml)<input type=`"hidden`" name=`"backup`" value=`"$(E $b.Name)`"><button data-busy=`"Herstellen...`">Herstellen</button></form>"
            "<tr><td data-label=`"Gemaakt`">$(E $b.CreatedAt.ToString('yyyy-MM-dd HH:mm:ss'))</td><td data-label=`"Soort`">$(E $b.Label)</td><td data-label=`"Grootte`">$(E $b.SizeMB) MB</td><td>$restore</td></tr>"
        }
        if (-not $brows) { $brows = '<tr><td colspan="4" class="muted">Nog geen back-ups.</td></tr>' }
        $otherHosts = @(Get-GsmHost | Where-Object Name -ne $s.Host | ForEach-Object Name)
        $copies = @(); $copiesError = $null
        if ($s.BackupCopyTo) {
            try { $copies = @(Get-GameServerBackup -Name $name -HostName $s.BackupCopyTo) } catch { $copiesError = $_.Exception.Message }
        }
        $copyHtml = Get-GsmBackupCopyHtml -Name $name -OtherHosts $otherHosts -CopyTo $s.BackupCopyTo -Copies $copies -CopiesError $copiesError
        $hours = [int]"0$($WebEvent.Query['hours'])"
        if ($hours -notin 1, 6, 24, 168) { $hours = 24 }
        $memProfile = Get-GameProfile -Id $s.Game
        $javaGame = [bool]((Get-GsmWebProperty $memProfile 'JavaHeap') -or (Get-GsmWebProperty $memProfile 'MemoryEnv'))
        $memArgs = @{ MaxMemoryGB = $(if ($javaGame) { [int]$s.MaxMemoryGB } else { 0 }); MinMemoryGB = [int]$memProfile.MinResources.MemoryGB; RestartNeeded = ($javaGame -and $s.Status -in 'Running', 'Recovered', 'Unresponsive', 'Starting', 'NotReady') }
        $usageHtml = try { Get-GsmUsageHtml -Name $name -Samples @(Get-GameServerUsage -Name $name -Hours $hours) -Hours $hours @memArgs } catch { "<section><h2>Gebruik</h2><div class=`"flash error`">$(E $_.Exception.Message)</div></section>" }
        $logs = @(Get-GsmLog -Server $name -Since (Get-Date).AddDays(-2) -First 6)
        $lrows = foreach ($l in $logs) {
            "<tr class=`"$(Get-GsmLevelClass $l.level)`"><td class=`"time`" data-label=`"Tijd`">$(E ([datetime]$l.timestamp).ToString('dd/MM HH:mm:ss'))</td><td data-label=`"Niveau`">$(E $l.level)</td><td data-label=`"Gebruiker`">$(E $l.user)</td><td data-label=`"Bericht`">$(E $l.message)</td></tr>"
        }
        $body = @"
<section id="status" data-live>$nextHtml<table>
<tr><th>Status</th><td>$(Get-GsmBadgeHtml $s.Status)$(if ($s.Error) { "<div class=`"hint bad`">$(E $s.Error)</div>" })</td></tr>
<tr><th>Klaar voor spelers</th><td>$health</td></tr>
<tr><th>Game</th><td>$(E $game)</td></tr><tr><th>Host</th><td>$(E $s.Host)</td></tr>
<tr><th>Poorten</th><td>$(E $s.Ports)</td></tr>
</table>
<p>$(Get-GsmServerActionHtml -Name $name -Status $s.Status -Detail)</p></section>
$joinHtml
$whitelistHtml
$actionsHtml
$usageHtml
$(Get-GsmUpdateHtml -Name $name -Image (Get-GameProfile -Id $s.Game).Image -LastUpdate $s.LastUpdate -UpdateCheck $s.UpdateCheck -Running:($s.Status -in 'Running', 'Recovered', 'Unresponsive'))
<section><h2>Back-ups</h2>
<p class="hint">Een back-up is een kopie van de wereld. Ging er iets mis (iets kapot, verkeerd veranderd)? Klik dan bij een back-up op <b>Herstellen</b> om terug te gaan naar dat moment. Er wordt automatisch een back-up gemaakt; met de knop <b>Back-up</b> bovenaan maak je er zelf een.</p>
<table class="cards"><thead><tr><th>Gemaakt</th><th>Soort</th><th>Grootte</th><th></th></tr></thead><tbody>$($brows -join '')</tbody></table>
$copyHtml</section>
<details class="advanced" id="console"><summary>Console <span class="hint">(voor gevorderden: live output van de server en commando's sturen)</span></summary>
$(Get-GsmLiveOutputHtml -Name $name)
<form method="post" action="/servers/$n/console">$(Get-GsmCsrfFieldHtml)<label for="command">Commando</label>
<input id="command" name="command" placeholder="say Hallo iedereen" required> <button data-busy="Versturen...">Versturen</button>
<div class="hint">Bijvoorbeeld <code>say Hallo iedereen</code> om een bericht in de chat te zetten. Het antwoord van de server verschijnt hierboven.</div></form></details>
<section><h2>Recente gebeurtenissen</h2><p class="hint">Wat er de laatste tijd met deze server gebeurde, en door wie.</p>
<table class="cards"><tbody>$($lrows -join '')</tbody></table><p><a href="/logs?server=$n">Alles bekijken</a></p></section>
$(Get-GsmMoveHtml -Name $name -OtherHosts $otherHosts)
<details class="advanced danger-zone"><summary>Server verwijderen</summary>
<form method="post" action="/servers/$n/remove" onsubmit="return confirm('Server $(E $name) verwijderen?')">$(Get-GsmCsrfFieldHtml)
<label><input type="checkbox" name="keepData" value="1" checked> Wereld bewaren (dan kun je later een server met dezelfde naam maken en verder spelen)</label>
<label><input type="checkbox" name="removeBackups" value="1"> Ook de back-ups verwijderen</label>
<p><button class="danger" data-busy="Verwijderen...">Server verwijderen</button></p></form></details>
<script>
// One player name for all action forms: typing it in one fills the others, and it is remembered.
(function () {
  const fields = document.querySelectorAll('input.player');
  let saved = '';
  try { saved = localStorage.getItem('gsm-player') || ''; } catch (e) { }
  fields.forEach(f => {
    if (saved) f.value = saved;
    f.addEventListener('input', () => {
      fields.forEach(o => { if (o !== f) o.value = f.value; });
      try { localStorage.setItem('gsm-player', f.value); } catch (e) { }
    });
  });
})();
</script>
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
            $referer = "$($WebEvent.Request.Headers['Referer'])"
            $back = if ($referer -match '/servers/[^/]+$') { "/servers/$([uri]::EscapeDataString($name))" } elseif ($referer -match '/servers$') { '/servers' } else { '/' }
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
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#console"
    }

    # Live output for the console (polled by the page every 2 seconds): only lines after ?after=<stamp>.
    Add-PodeRoute -Method Get -Path '/servers/:name/output' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $params = @{ Name = $WebEvent.Parameters['name']; Tail = 200 }
        if ($WebEvent.Query['after']) { $params.After = "$($WebEvent.Query['after'])" }
        try {
            $lines = @(Get-GameServerOutput @params)
            Write-PodeJsonResponse -Value (ConvertTo-GsmOutputJson -Lines $lines -After $params.After)
        }
        catch {
            Write-PodeJsonResponse -StatusCode 400 -Value @{ error = $_.Exception.Message }
        }
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/update' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        try {
            $r = Update-GameServer -Name $name -Confirm:$false
            Add-PodeFlashMessage -Name 'info' -Message "Server '$name': $($r.Message)"
        }
        catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message }
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#versie"
    }

    # The most memory a server may use. A running Java server (Minecraft) restarts for it.
    Add-PodeRoute -Method Post -Path '/servers/:name/memory' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $gb = 0
        if (-not [int]::TryParse("$($WebEvent.Data['maxMemory'])", [ref]$gb) -or $gb -lt 1 -or $gb -gt 256) {
            Add-PodeFlashMessage -Name 'error' -Message 'Vul een aantal GB in tussen 1 en 256.'
        }
        else {
            try { $r = Set-GameServerMemory -Name $name -MaxGB $gb -Restart -Confirm:$false; Add-PodeFlashMessage -Name 'info' -Message $r.Message }
            catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message }
        }
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#gebruik"
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/update-check' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        try {
            $r = Test-GameServerUpdate -Name $name
            Add-PodeFlashMessage -Name $(if ($r.UpdateAvailable) { 'error' } else { 'info' }) -Message $r.Message
        }
        catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message }
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#versie"
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/restore' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $backup = "$($WebEvent.Data['backup'])"
        $fromHost = "$($WebEvent.Data['fromHost'])"
        Invoke-GsmWebAction -Success "Server '$name' hersteld naar $backup (er is eerst een veiligheidsback-up gemaakt)." -ScriptBlock {
            if ($fromHost) { Restore-GameServer -Name $name -Backup $backup -FromHost $fromHost -Confirm:$false | Out-Null }
            else { Restore-GameServer -Name $name -Backup $backup -Confirm:$false | Out-Null }
        } | Out-Null
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))"
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/backup-copy' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $copyTo = "$($WebEvent.Data['copyTo'])"
        $msg = if ($copyTo) { "Elke back-up van '$name' gaat nu ook naar '$copyTo'." } else { "Back-ups van '$name' worden niet meer gekopieerd." }
        Invoke-GsmWebAction -Success $msg -ScriptBlock { Set-GameServerBackup -Name $name -CopyToHost $copyTo -Confirm:$false | Out-Null } | Out-Null
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#kopie"
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/backup-copy-now' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $to = (Get-GameServer -Name $name).BackupCopyTo
        Invoke-GsmWebAction -Success "Nieuwste back-up van '$name' gekopieerd naar '$to' (controlegetal klopt)." -ScriptBlock {
            if (-not $to) { throw 'Kies eerst een host voor de kopie.' }
            Copy-GameServerBackup -Name $name -DestinationHost $to -Confirm:$false | Out-Null
        } | Out-Null
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#kopie"
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/move' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $destination = "$($WebEvent.Data['destination'])"
        Invoke-GsmWebAction -Success "Server '$name' staat nu op '$destination'. Spelers gebruiken het nieuwe adres (zie Meedoen)." -ScriptBlock {
            Move-GameServer -Name $name -DestinationHost $destination -Confirm:$false | Out-Null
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

    Add-PodeRoute -Method Post -Path '/servers/:name/action' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $d = $WebEvent.Data
        $values = @{}
        foreach ($k in @($d.Keys)) { if ("$k" -like 'f_*') { $values["$k".Substring(2)] = "$($d[$k])" } }
        try {
            $act = Get-GameServerAction -Name $name | Where-Object Id -eq "$($d['action'])"
            $answer = Invoke-GameServerAction -Name $name -Action "$($d['action'])" -Values $values
            if (-not "$answer".Trim()) { $answer = '(gedaan; de server gaf geen antwoord)' }
            Add-PodeFlashMessage -Name 'action' -Message "$($act.Label)`n$answer"
        }
        catch { Add-PodeFlashMessage -Name 'actionerror' -Message $_.Exception.Message }
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#acties"
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/whitelist' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $player = "$($WebEvent.Data['player'])".Trim()
        switch ("$($WebEvent.Data['op'])") {
            'add' { Invoke-GsmWebAction -Success "'$player' staat op de whitelist." -ScriptBlock { Add-GameServerWhitelist -Name $name -Player $player } | Out-Null }
            'remove' { Invoke-GsmWebAction -Success "'$player' is van de whitelist gehaald." -ScriptBlock { Remove-GameServerWhitelist -Name $name -Player $player } | Out-Null }
            'on' { Invoke-GsmWebAction -Success 'Whitelist staat aan: alleen spelers op de lijst kunnen erop.' -ScriptBlock { Set-GameServerWhitelist -Name $name -Enabled $true } | Out-Null }
            'off' { Invoke-GsmWebAction -Success 'Whitelist staat uit: iedereen met het adres kan erop.' -ScriptBlock { Set-GameServerWhitelist -Name $name -Enabled $false } | Out-Null }
            default { Add-PodeFlashMessage -Name 'error' -Message 'Onbekende whitelist-actie.' }
        }
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#whitelist"
    }

    Add-PodeRoute -Method Post -Path '/servers/:name/cheats' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $on = "$($WebEvent.Data['enable'])" -eq '1'
        $msg = if ($on) { "Cheats staan aan voor '$name'. De knoppen voor items, voertuigen en ervaring werken zodra de server klaar is." } else { "Cheats staan uit voor '$name'." }
        Invoke-GsmWebAction -Success $msg -ScriptBlock { Set-GameServerCheatMode -Name $name -Enabled $on -Restart -WarningAction SilentlyContinue } | Out-Null
        Move-PodeResponseUrl -Url "/servers/$([uri]::EscapeDataString($name))#acties"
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

    # Internet guide of a game (docs/<InternetGuide> from its profile), rendered from Markdown.
    $docsPath = Join-Path $PSScriptRoot '..' 'docs'
    Add-PodeRoute -Method Get -Path '/help/internet/:game' -Authentication Login -ArgumentList $docsPath -ScriptBlock {
        param($docs)
        $gp = Get-GameProfile | Where-Object Id -eq $WebEvent.Parameters['game']
        $file = if ($gp -and $gp.PSObject.Properties['InternetGuide']) { $gp.InternetGuide }
        # Only a plain file name from a profile (also checked when profiles are loaded), never a path.
        if (-not $file -or $file -cnotmatch '^[a-z0-9][a-z0-9-]*\.md$' -or -not (Test-Path (Join-Path $docs $file))) {
            Set-PodeResponseStatus -Code 404; return
        }
        # General version: example values; each server of this game links to its own version.
        $guide = ConvertTo-GsmGuideHtml -Path (Join-Path $docs $file) -Values (Get-GsmGuideValue -GameProfile $gp)
        $own = @(try { Get-GameServer | Where-Object Game -eq $gp.Id } catch { @() }) | ForEach-Object {
            "<a href=`"/servers/$([uri]::EscapeDataString($_.Name))/online`">$(E $_.Name)</a>"
        }
        $note = if ($own) { "<div class=`"guide-own`">Dit is de algemene uitleg met voorbeeldwaarden. Met de gegevens van jouw server ingevuld: $($own -join ', ').</div>" } else { '' }
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title $guide.Title -Body "$note<section class=`"guide`">$($guide.Html)</section>")
    }

    # The internet guide of one server, with its own ports and this computer's address filled in.
    Add-PodeRoute -Method Get -Path '/servers/:name/online' -Authentication Login -ArgumentList $docsPath -ScriptBlock {
        param($docs)
        Initialize-GsmWebRequest
        $name = $WebEvent.Parameters['name']
        $s = try { Get-GameServer -Name $name } catch { $null }
        if (-not $s) { Set-PodeResponseStatus -Code 404; return }
        $gp = Get-GameProfile -Id $s.Game
        $file = if ($gp.PSObject.Properties['InternetGuide']) { $gp.InternetGuide }
        if (-not $file -or $file -cnotmatch '^[a-z0-9][a-z0-9-]*\.md$' -or -not (Test-Path (Join-Path $docs $file))) { Set-PodeResponseStatus -Code 404; return }
        $join = try { Get-GameServerJoinInfo -Name $name } catch { $null }
        $ip = if ($join -and @($join.Addresses).Count) { "$(@($join.Addresses)[0])" -replace ':\d+$', '' } else { $null }
        $guide = ConvertTo-GsmGuideHtml -Path (Join-Path $docs $file) -Values (Get-GsmGuideValue -GameProfile $gp -Name $name -Ports "$($s.Ports)" -Address $ip)
        $n = [uri]::EscapeDataString($name)
        $note = "<div class=`"guide-own`">De gegevens van server <b>$(E $name)</b> zijn al ingevuld. <a href=`"/servers/$n#join`">Terug naar de server</a></div>"
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title $guide.Title -Body "$note<section class=`"guide`">$($guide.Html)</section>")
    }

    # How to use the web interface on a phone: the live address on top, then docs/gsm-verbinden.md.
    Add-PodeRoute -Method Get -Path '/help/gsm' -Authentication Login -ArgumentList $docsPath, $Address, $Port -ScriptBlock {
        param($docs, $listen, $webPort)
        $guide = ConvertTo-GsmGuideHtml -Path (Join-Path $docs 'gsm-verbinden.md')
        $live = Get-GsmPhoneAccessHtml -ListenAddress $listen -Port $webPort -LanAddresses @(Get-GsmLanAddress)
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title $guide.Title -Body "$live<section class=`"guide`">$($guide.Html)</section>")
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

    # --- Games (own game profiles) -----------------------------------------------------
    Add-PodeRoute -Method Get -Path '/games' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $rows = foreach ($g in @(Get-GameProfile)) {
            $port = (@($g.Ports) | ForEach-Object { "$($_.ContainerPort)/$($_.Protocol)" }) -join ', '
            $kind = if ($g.BuiltIn) { '<span class="muted">Ingebouwd</span>' } else { 'Eigen' }
            "<tr><td data-label=`"Game`"><a href=`"/games/$([uri]::EscapeDataString($g.Id))`">$(E $g.DisplayName)</a></td><td data-label=`"Id`">$(E $g.Id)</td><td data-label=`"Image`">$(E $g.Image)</td><td data-label=`"Poorten`">$(E $port)</td><td data-label=`"Soort`">$kind</td></tr>"
        }
        $body = @"
<section><table class="cards"><thead><tr><th>Game</th><th>Id</th><th>Image</th><th>Poorten</th><th>Soort</th></tr></thead><tbody>$($rows -join '')</tbody></table></section>
<section><h2>Eigen game toevoegen</h2>
<p class="hint">Elke game met een Docker-image kan. Na het toevoegen kun je hem testen en staat hij bij "Nieuwe server".</p>
$(Get-GsmGameFormHtml)</section>
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Games' -Body $body -Active '/games')
    }

    Add-PodeRoute -Method Post -Path '/games' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $d = $WebEvent.Data
        $id = "$($d['id'])"
        $ports = @("game $("$($d['port'])".Trim())/$($d['protocol'])") + @("$($d['extraPorts'])" -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $params = @{
            Id = $id; DisplayName = "$($d['displayName'])"; Image = "$($d['image'])"; DataPath = "$($d['dataPath'])"
            Port = $ports
            MinMemoryGB = [math]::Max(1, [int]"0$($d['minMemory'])"); MinCpuCores = [math]::Max(1, [int]"0$($d['minCpu'])"); MinDiskGB = [math]::Max(1, [int]"0$($d['minDisk'])")
            StartupTimeoutSeconds = [math]::Min(7200, [math]::Max(60, 60 * [int]"0$($d['startupMinutes'])"))
            Environment = @("$($d['environment'])" -split "`r?`n")
            BackupPath = @("$($d['backupPaths'])" -split ',')
            Description = "$($d['description'])"
            JoinHint = if ("$($d['joinHint'])".Trim()) { "$($d['joinHint'])" } else { 'Spelers verbinden met het adres en de poort op de pagina van de server.' }
            Force = ("$($d['replace'])" -eq '1')
        }
        if ("$($d['readyIsRegex'])" -eq '1') { $params.ReadyPattern = "$($d['ready'])" } else { $params.ReadyText = "$($d['ready'])" }
        $saved = Invoke-GsmWebAction -Success "Game '$id' is opgeslagen. Test hem hieronder voor je er een server van maakt." -ScriptBlock { New-GameProfile @params -Confirm:$false }
        if ($saved) { Move-PodeResponseUrl -Url "/games/$([uri]::EscapeDataString($id))" }
        elseif ($params.Force) { Move-PodeResponseUrl -Url "/games/$([uri]::EscapeDataString($id))" }
        else { Move-PodeResponseUrl -Url '/games' }
    }

    Add-PodeRoute -Method Get -Path '/games/:id' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $id = $WebEvent.Parameters['id']
        try { $g = Get-GameProfile -Id $id } catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message; Move-PodeResponseUrl -Url '/games'; return }
        $n = [uri]::EscapeDataString($id)
        $ports = (@($g.Ports) | ForEach-Object { "$($_.Name) $($_.ContainerPort)/$($_.Protocol)" }) -join ', '
        $hosts = (Get-GsmHost | ForEach-Object { "<option value=`"$(E $_.Name)`">$(E $_.Name)</option>" }) -join ''
        $minutes = if ($g.PSObject.Properties['StartupTimeoutSeconds']) { [math]::Min(10, [math]::Ceiling($g.StartupTimeoutSeconds / 60)) } else { 5 }
        $servers = @(try { Get-GameServer } catch { @() }) | Where-Object Game -eq $id
        $manage = if ($g.BuiltIn) {
            '<p class="hint">Ingebouwde game: kan niet bewerkt of verwijderd worden.</p>'
        }
        else {
            $remove = if ($servers) { "<p class=`"hint`">Verwijderen kan pas als er geen servers meer van deze game zijn ($(E (($servers.Name) -join ', ')))</p>" }
                      else { Get-GsmButtonHtml -Action "/games/$n/remove" -Label 'Game verwijderen' -Class 'danger' -ConfirmText "Game $id verwijderen?" }
            "<section><h2>Bewerken</h2>$(Get-GsmGameFormHtml -GameProfile $g)</section><section><h2>Verwijderen</h2>$remove</section>"
        }
        $body = @"
<section><table>
<tr><th>Naam</th><td>$(E $g.DisplayName)</td></tr><tr><th>Image</th><td>$(E $g.Image)</td></tr>
<tr><th>Datamap</th><td>$(E $g.DataPath)</td></tr><tr><th>Poorten</th><td>$(E $ports)</td></tr>
<tr><th>Minimum</th><td>$(E $g.MinResources.MemoryGB) GB RAM &middot; $(E $g.MinResources.CpuCores) cores &middot; $(E $g.MinResources.DiskGB) GB schijf</td></tr>
<tr><th>Klaar-regel (regex)</th><td><code>$(E $g.ReadyPattern)</code></td></tr>
</table></section>
<section><h2>Testen</h2>
<p class="hint">Start de game even in een tijdelijke container en wacht op de klaar-regel. De container wordt daarna altijd verwijderd. De eerste keer wordt het image gedownload.</p>
<form method="post" action="/games/$n/test">$(Get-GsmCsrfFieldHtml)<div class="grid">
<div><label for="thost">Host</label><select id="thost" name="host">$hosts</select></div>
<div><label for="tmin">Maximaal wachten (minuten)</label><input id="tmin" name="minutes" type="number" min="1" max="10" value="$minutes"></div>
</div><p><button class="primary" data-busy="Bezig met testen...">Testen</button></p>
<div class="busy-note flash info">Het image wordt gedownload en gestart. Laat deze pagina open.</div></form></section>
$manage
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title "Game: $($g.DisplayName)" -Body $body -Active '/games')
    }

    Add-PodeRoute -Method Post -Path '/games/:id/test' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $id = $WebEvent.Parameters['id']
        $minutes = [math]::Min(10, [math]::Max(1, [int]"0$($WebEvent.Data['minutes'])"))
        try {
            $r = Test-GameProfile -Id $id -HostName "$($WebEvent.Data['host'])" -TimeoutSeconds (60 * $minutes) -WarningAction SilentlyContinue
            $verdict = switch ($r.Result) {
                'Ready'   { "Gelukt: de klaar-regel verscheen na $($r.Seconds) s. Je kunt er nu een server van maken." }
                'Timeout' { "De klaar-regel verscheen niet binnen $minutes min. Staat de juiste regel hieronder in de log? Pas dan de klaar-regel aan." }
                default   { "De container stopte vanzelf (exitcode $($r.ExitCode)). Kijk in de log hieronder wat er misging (vaak een ontbrekende omgevingsvariabele)." }
            }
            $kind = if ($r.Result -eq 'Ready') { 'info' } else { 'error' }
            Add-PodeFlashMessage -Name $kind -Message $verdict
            Add-PodeFlashMessage -Name 'console' -Message ("Laatste logregels:`n" + (@($r.LogTail) -join "`n"))
        }
        catch { Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message }
        Move-PodeResponseUrl -Url "/games/$([uri]::EscapeDataString($id))"
    }

    Add-PodeRoute -Method Post -Path '/games/:id/remove' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $id = $WebEvent.Parameters['id']
        $ok = Invoke-GsmWebAction -Success "Game '$id' verwijderd." -ScriptBlock { Remove-GameProfile -Id $id -Confirm:$false; $true }
        if ($ok) { Move-PodeResponseUrl -Url '/games' } else { Move-PodeResponseUrl -Url "/games/$([uri]::EscapeDataString($id))" }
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

    # --- Notifications (Discord) ------------------------------------------------------------
    Add-PodeRoute -Method Get -Path '/notifications' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        $n = Get-GsmNotification
        $state = if ($n.Enabled) { "<span class=`"badge ok`">Aan</span> Berichten gaan naar <code>$(E $n.Webhook)</code>" } else { '<span class="badge muted">Uit</span> Er is nog geen webhook ingesteld.' }
        $boxes = ($n.Events | ForEach-Object {
            $c = if ($_.Enabled) { ' checked' } else { '' }
            "<label class=`"inline-check left`"><input type=`"checkbox`" name=`"ev`" value=`"$(E $_.Event)`"$c> $(E $_.Title)</label>"
        }) -join ''
        $test = if ($n.Enabled) { (Get-GsmButtonHtml -Action '/notifications/test' -Label 'Testbericht sturen' -Busy 'Versturen...') + ' ' + (Get-GsmButtonHtml -Action '/notifications/disable' -Label 'Meldingen uitzetten' -Class 'danger' -ConfirmText 'Discord-meldingen uitzetten?') } else { '' }
        $body = @"
<p class="lead">Krijg een bericht in Discord als er iets gebeurt terwijl je niet kijkt: een server crasht, hangt of is weer online, of een back-up mislukt.</p>
<section><p>$state</p><div class="actions">$test</div></section>
<section><h2>Instellen</h2>
<ol class="hint"><li>Open in Discord het kanaal waar de berichten moeten komen, en klik op het tandwiel (<b>Kanaal bewerken</b>).</li>
<li>Kies <b>Integraties</b> &rarr; <b>Webhooks</b> &rarr; <b>Nieuwe webhook</b>, en dan <b>Webhook-URL kopi&euml;ren</b>.</li>
<li>Plak de URL hieronder en klik op <b>Opslaan</b>. Stuur daarna een testbericht.</li></ol>
<form method="post" action="/notifications">$(Get-GsmCsrfFieldHtml)
<label for="webhook">Webhook-URL</label>
<input id="webhook" name="webhook" type="password" autocomplete="off" spellcheck="false" placeholder="$(if ($n.Enabled) { 'laat leeg om de huidige te houden' } else { 'https://discord.com/api/webhooks/...' })">
<div class="hint">Houd de URL geheim: wie hem heeft, kan berichten in je kanaal zetten.</div>
<label>Waarvoor wil je een bericht?</label><div class="checks">$boxes</div>
<p><button class="primary" data-busy="Opslaan...">Opslaan</button></p></form></section>
"@
        Write-PodeHtmlResponse -Value (ConvertTo-GsmPage -Title 'Meldingen' -Body $body -Active '/notifications')
    }

    Add-PodeRoute -Method Post -Path '/notifications' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        # Pode joins a field that is sent several times (checkboxes) with commas.
        $params = @{ Events = @(@($WebEvent.Data['ev']) | ForEach-Object { "$_" -split ',' } | Where-Object { $_ }) }
        $url = "$($WebEvent.Data['webhook'])".Trim()
        if ($url) { $params.DiscordWebhookUrl = $url }
        Invoke-GsmWebAction -Success 'Meldingen opgeslagen.' -ScriptBlock { Set-GsmNotification @params | Out-Null } | Out-Null
        Move-PodeResponseUrl -Url '/notifications'
    }

    Add-PodeRoute -Method Post -Path '/notifications/test' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        Invoke-GsmWebAction -Success 'Testbericht verstuurd. Kijk in je Discord-kanaal.' -ScriptBlock { Send-GsmTestNotification } | Out-Null
        Move-PodeResponseUrl -Url '/notifications'
    }

    Add-PodeRoute -Method Post -Path '/notifications/disable' -Authentication Login -ScriptBlock {
        Initialize-GsmWebRequest
        Invoke-GsmWebAction -Success 'Discord-meldingen staan uit.' -ScriptBlock { Set-GsmNotification -Disable | Out-Null } | Out-Null
        Move-PodeResponseUrl -Url '/notifications'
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
