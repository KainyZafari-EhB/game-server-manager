# HTML helpers for the web interface. No game-server logic here: pages only show what cmdlets return.

function E {
    # HTML-encode every value that goes into a page.
    param($Value)
    [System.Net.WebUtility]::HtmlEncode("$Value")
}

function Get-GsmStatusClass {
    # Colour of a server/health status badge.
    param([string]$Status)
    switch ($Status) {
        { $_ -in 'Running', 'Healthy' } { 'ok'; break }
        { $_ -in 'Recovered', 'Starting' } { 'info'; break }
        'Stopped' { 'muted'; break }
        { $_ -in 'Unknown', 'NotReady' } { 'warn'; break }
        default { 'bad' }   # Crashed, Missing, GaveUp
    }
}

function Get-GsmLevelClass {
    # Colour of a log row: only warnings and errors stand out, normal lines stay readable.
    param([string]$Level)
    switch ($Level) {
        'ERROR' { 'bad' }
        'WARNING' { 'warn' }
        'DEBUG' { 'muted' }
        default { '' }
    }
}

function Get-GsmStatusLabel {
    # Dutch label for a status (the cmdlets keep the English values).
    param([string]$Status)
    $labels = @{
        Running = 'Draait'; Stopped = 'Gestopt'; Crashed = 'Gecrasht'; Recovered = 'Hersteld'
        Missing = 'Container ontbreekt'; Unknown = 'Onbekend (host onbereikbaar)'
        Healthy = 'Gezond'; Starting = 'Start op'; NotReady = 'Niet klaar'; GaveUp = 'Opgegeven'
    }
    if ($labels.ContainsKey($Status)) { $labels[$Status] } else { $Status }
}

function Get-GsmBadgeHtml {
    param([string]$Status)
    "<span class=`"badge $(Get-GsmStatusClass $Status)`">$(E (Get-GsmStatusLabel $Status))</span>"
}

function Get-GsmGameNameMap {
    # Game id -> display name, e.g. 'minecraft-java' -> 'Minecraft (Java Edition)'.
    $map = @{}
    foreach ($p in @(Get-GameProfile)) { $map[$p.Id] = $p.DisplayName }
    $map
}

function Get-GsmServerActionHtml {
    <#
    .SYNOPSIS
        Only the buttons that make sense for the current status.
    #>
    param([Parameter(Mandatory)][string]$Name, [string]$Status, [switch]$Detail)
    $n = [uri]::EscapeDataString($Name)
    $buttons = switch ($Status) {
        { $_ -in 'Running', 'Recovered' } {
            Get-GsmButtonHtml -Action "/servers/$n/stop" -Label 'Stop' -Busy 'Stoppen...'
            if ($Detail) { Get-GsmButtonHtml -Action "/servers/$n/save" -Label 'Opslaan' -Busy 'Opslaan...' }
            Get-GsmButtonHtml -Action "/servers/$n/backup" -Label 'Back-up' -Busy 'Back-up maken...'
            break
        }
        'Unknown' { "<span class=`"hint`">Host niet bereikbaar</span>"; break }
        'Missing' {
            Get-GsmButtonHtml -Action "/servers/$n/repair" -Label 'Herstellen' -Class 'primary' -Busy 'Opnieuw aanmaken...' -ConfirmText 'De container opnieuw aanmaken? De wereld blijft behouden.'
            "<span class=`"hint`">Container ontbreekt</span>"
            break
        }
        default {
            Get-GsmButtonHtml -Action "/servers/$n/start" -Label 'Start' -Class 'primary' -Busy 'Starten...'
            Get-GsmButtonHtml -Action "/servers/$n/backup" -Label 'Back-up' -Busy 'Back-up maken...'
        }
    }
    "<div class=`"actions`">$(@($buttons) -join ' ')</div>"
}

function Get-GsmCsrfFieldHtml {
    "<input type=`"hidden`" name=`"pode.csrf`" value=`"$(E (New-PodeCsrfToken))`">"
}

function Get-GsmButtonHtml {
    # A one-button form (POST) with CSRF token. -Busy: button text while the action runs.
    param([string]$Action, [string]$Label, [string]$Class = '', [string]$ConfirmText, [string]$Busy)
    $onSubmit = if ($ConfirmText) { " onsubmit=`"return confirm('$(E $ConfirmText)')`"" } else { '' }
    $busyAttr = if ($Busy) { " data-busy=`"$(E $Busy)`"" } else { '' }
    "<form method=`"post`" action=`"$(E $Action)`" class=`"inline`"$onSubmit>$(Get-GsmCsrfFieldHtml)<button class=`"$Class`"$busyAttr>$(E $Label)</button></form>"
}

function Invoke-GsmWebAction {
    <#
    .SYNOPSIS
        Runs a cmdlet call for a form post and turns the outcome into a flash message
        (errors are shown in red with the cmdlet's own explanation).
    #>
    param([Parameter(Mandatory)][scriptblock]$ScriptBlock, [Parameter(Mandatory)][string]$Success)
    try {
        $result = & $ScriptBlock
        Add-PodeFlashMessage -Name 'info' -Message $Success
        $result
    }
    catch {
        Add-PodeFlashMessage -Name 'error' -Message $_.Exception.Message
    }
}

function Initialize-GsmWebRequest {
    # Records the logged-in user in the audit trail for everything this request does.
    Set-GsmAuditUser -UserName $WebEvent.Auth.User.Name
}

function Get-GsmNoteHtml {
    # A join-info note (Level: info, warning, error) as a coloured line, with a help link.
    param([Parameter(Mandatory)]$Note)
    $cls = switch ($Note.Level) { 'error' { 'flash error' } 'warning' { 'flash warn' } default { 'hint' } }
    $text = E ($Note.Message -replace '\s*Zie docs/unturned-gslt\.md\.?', '')
    if ($Note.Help -eq 'gslt') { $text += ' <a href="/help/gslt">Zo maak je een token.</a>' }
    "<div class=`"$cls`">$text</div>"
}

function Get-GsmServerLiveHtml {
    <#
    .SYNOPSIS
        The parts of a server page that refresh by themselves: status (#status) and join info
        (#joininfo). Used by the page and by /servers/:name/live, so the refresh does not run
        the slow parts of the page (backups list, logs) every 15 seconds.
    #>
    param([Parameter(Mandatory)][string]$Name)
    $s = Get-GameServer -Name $Name
    $gp = Get-GameProfile -Id $s.Game
    $health = try {
        $h = Test-GameServerHealth -Name $Name
        "Draait: $(if ($h.Running) {'ja'} else {'nee'}) &middot; Klaar: $(if ($h.Ready) {'ja'} else {'nee'})"
    } catch { "<span class=`"bad`">$(E $_.Exception.Message)</span>" }
    $version = if ($s.GameVersion) { E $s.GameVersion }
               elseif ($gp.PSObject.Properties['Version'] -and $gp.Version -and $gp.Version.Method -eq 'Env') { '<span class="warn">niet vastgezet: herstel de server om de versie vast te zetten</span>' }
               else { 'nieuwste (bijwerken met Update-GameServer)' }
    $status = @"
<section id="status" data-live><table>
<tr><th>Status</th><td>$(Get-GsmBadgeHtml $s.Status)$(if ($s.Error) { "<div class=`"hint bad`">$(E $s.Error)</div>" })</td></tr>
<tr><th>Game</th><td>$(E $gp.DisplayName)</td></tr><tr><th>Versie</th><td>$version</td></tr><tr><th>Host</th><td>$(E $s.Host)</td></tr>
<tr><th>Poorten</th><td>$(E $s.Ports)</td></tr><tr><th>Healthcheck</th><td>$health</td></tr>
</table>
<p>$(Get-GsmServerActionHtml -Name $Name -Status $s.Status -Detail)</p></section>
"@
    $join = Get-GameServerJoinInfo -Name $Name
    $rows = @("<tr><th>Adres (zelfde netwerk)</th><td>$((@($join.Addresses) | ForEach-Object { "<code>$(E $_)</code>" }) -join ' ') <span class=`"hint`">$(E $join.Protocol.ToUpper())</span></td></tr>")
    if ($join.ServerCode) {
        $rows += "<tr><th>Server Code</th><td><code id=`"serverCode`">$(E $join.ServerCode)</code> <button type=`"button`" onclick=`"navigator.clipboard.writeText(document.getElementById('serverCode').textContent); this.textContent='Gekopieerd'`">Kopi&euml;ren</button><div class=`"hint`">In Unturned: Play &rarr; Connect &rarr; vul de code in bij &quot;Host or Server Code&quot;.</div></td></tr>"
    }
    $rows += "<tr><th>Wachtwoord</th><td>$(if ($join.PasswordRequired) { 'ja' } else { 'nee' })</td></tr>"
    if ($gp.PSObject.Properties['LoginTokenFile'] -and $gp.LoginTokenFile) {
        $state = if ($join.LoginTokenValid -eq $false) { '<span class="badge bad">Ongeldig</span>' } elseif ($join.LoginTokenSet) { '<span class="badge ok">Ingesteld</span>' } else { '<span class="badge warn">Niet ingesteld</span>' }
        $rows += "<tr><th>Steam login token</th><td>$state</td></tr>"
    }
    $notes = (@($join.Notes) | ForEach-Object { Get-GsmNoteHtml -Note $_ }) -join ''
    [pscustomobject]@{
        Server   = $s
        Profile  = $gp
        Join     = $join
        Status   = $status
        JoinInfo = "<div id=`"joininfo`" data-live><table>$($rows -join '')</table>$notes</div>"
    }
}

function Get-GsmWhitelistHtml {
    <#
    .SYNOPSIS
        The whitelist section of a server page: on/off, the players (each with a remove button),
        changes still waiting for the server, and a form to add players.
    #>
    param([Parameter(Mandatory)][string]$Name)
    $n = [uri]::EscapeDataString($Name)
    try { $wl = Get-GameServerWhitelist -Name $Name }
    catch { return "<section id=`"whitelist`"><h2>Whitelist</h2><div class=`"flash error`">$(E $_.Exception.Message)</div></section>" }
    $state = if ($wl.Enabled) {
        '<span class="badge ok">Aan</span> alleen spelers op de lijst kunnen verbinden ' +
        (Get-GsmButtonHtml -Action "/servers/$n/whitelist/off" -Label 'Uitzetten' -Busy 'Uitzetten...' -ConfirmText 'Whitelist uitzetten? Dan kan iedereen met het adres verbinden.')
    }
    else {
        '<span class="badge warn">Uit</span> iedereen met het adres kan verbinden ' +
        (Get-GsmButtonHtml -Action "/servers/$n/whitelist/on" -Label 'Aanzetten' -Class 'primary' -Busy 'Aanzetten...')
    }
    $rows = foreach ($p in $wl.Players) {
        "<tr><td data-label=`"Speler`">$(E $p)</td><td>$(Get-GsmButtonHtml -Action "/servers/$n/whitelist/remove?player=$([uri]::EscapeDataString($p))" -Label 'Verwijderen' -Class 'danger' -Busy 'Verwijderen...')</td></tr>"
    }
    if (-not $rows) { $rows = '<tr><td colspan="2" class="muted">Nog niemand op de whitelist.</td></tr>' }
    $pending = if ($wl.Pending) {
        "<div class=`"flash warn`">Wacht tot de server draait: $((@($wl.Pending) | ForEach-Object { "<code>$(E $_)</code>" }) -join ' ')</div>"
    } else { '' }
    @"
<section id="whitelist"><h2>Whitelist</h2>
<p>$state</p>$pending
<table class="cards"><tbody>$($rows -join '')</tbody></table>
<form method="post" action="/servers/$n/whitelist/add">$(Get-GsmCsrfFieldHtml)<label for="player">Speler toevoegen</label>
<input id="player" name="player" required pattern="[A-Za-z0-9_]{3,16}" placeholder="Minecraft-naam" autocomplete="off" spellcheck="false">
<button class="primary" data-busy="Toevoegen...">Toevoegen</button>
<div class="hint">De Minecraft-naam van de speler (3-16 letters, cijfers of _). Draait de server niet, dan gebeurt het zodra hij draait.</div></form>
</section>
"@
}

function ConvertTo-GsmPage {
    param([Parameter(Mandatory)][string]$Title, [string]$Body = '', [string]$Active = '', [string]$LiveUrl = '')
    $user = if ($WebEvent.Auth -and $WebEvent.Auth.User) { $WebEvent.Auth.User.Name } else { $null }
    $flash = ''
    foreach ($kind in 'error', 'info', 'console') {
        foreach ($m in @(Get-PodeFlashMessage -Name $kind | Where-Object { $_ })) {
            if ($kind -eq 'console') { $flash += "<pre class=`"console`">$(E $m)</pre>" }
            else { $flash += "<div class=`"flash $kind`">$(E $m)</div>" }
        }
    }
    $nav = ''
    if ($user) {
        $links = [ordered]@{ '/' = 'Servers'; '/servers/new' = 'Nieuwe server'; '/hosts' = 'Hosts'; '/logs' = 'Logs'; '/reports' = 'Rapporten' }
        $items = foreach ($k in $links.Keys) {
            $cls = if ($k -eq $Active) { ' class="active"' } else { '' }
            "<a href=`"$k`"$cls>$($links[$k])</a>"
        }
        $nav = "<nav>$($items -join '')<span class=`"user`">$(E $user) $(Get-GsmButtonHtml -Action '/logout' -Label 'Afmelden' -Class 'link')</span></nav>"
    }
    @"
<!doctype html>
<html lang="nl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>$(E $Title) - Game Server Manager</title>
<style>
:root{--bg:#f6f7f9;--card:#fff;--text:#1d2329;--muted:#6b7280;--line:#e3e6ea;--accent:#2563eb;--ok:#15803d;--bad:#b91c1c;--warn:#b45309;--info:#1d4ed8}
@media (prefers-color-scheme: dark){:root{--bg:#111418;--card:#1a1f25;--text:#e6e8eb;--muted:#9aa3ad;--line:#2b323a;--accent:#60a5fa;--ok:#4ade80;--bad:#f87171;--warn:#fbbf24;--info:#93c5fd}}
*{box-sizing:border-box}body{margin:0;font-family:system-ui,sans-serif;background:var(--bg);color:var(--text)}
nav{display:flex;flex-wrap:wrap;gap:.25rem;align-items:center;padding:.6rem 1rem;background:var(--card);border-bottom:1px solid var(--line)}
nav a{padding:.4rem .7rem;border-radius:6px;color:var(--text);text-decoration:none}nav a.active,nav a:hover{background:var(--bg)}
nav .user{margin-left:auto;color:var(--muted)}main{max-width:1100px;margin:0 auto;padding:1rem}
h1{font-size:1.4rem}section{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:1rem;margin:1rem 0;overflow-x:auto}
table{border-collapse:collapse;width:100%}th,td{padding:.45rem .6rem;border-bottom:1px solid var(--line);text-align:left;vertical-align:top}
th{color:var(--muted);font-weight:600;font-size:.85rem}
.badge{display:inline-block;padding:.1rem .5rem;border-radius:999px;font-size:.8rem;font-weight:600;border:1px solid currentColor}
.ok{color:var(--ok)}.bad{color:var(--bad)}.warn{color:var(--warn)}.info{color:var(--info)}.muted{color:var(--muted)}
tr.bad td{color:var(--bad)}tr.warn td{color:var(--warn)}
.flash{padding:.6rem .8rem;border-radius:8px;margin:.5rem 0;border:1px solid}.flash.error{color:var(--bad);border-color:var(--bad)}.flash.warn{color:var(--warn);border-color:var(--warn)}code{font-family:ui-monospace,monospace;background:var(--bg);padding:.1rem .35rem;border-radius:4px}.flash.info{color:var(--ok);border-color:var(--ok)}
form.inline{display:inline}button{font:inherit;padding:.35rem .7rem;border-radius:6px;border:1px solid var(--line);background:var(--bg);color:var(--text);cursor:pointer}
button.primary{background:var(--accent);border-color:var(--accent);color:#fff}button.danger{color:var(--bad);border-color:var(--bad)}button.link{border:0;background:none;color:var(--accent);padding:0 .3rem}
label{display:block;margin:.5rem 0 .2rem;font-weight:600}input,select{font:inherit;padding:.4rem;border:1px solid var(--line);border-radius:6px;background:var(--bg);color:var(--text);width:100%;max-width:360px}
input[type=checkbox]{width:auto}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:.5rem 1rem}
td.time{white-space:nowrap}.actions{display:flex;flex-wrap:wrap;gap:.35rem}button:disabled{opacity:.6;cursor:wait}
.busy-note{display:none;margin-top:.5rem}.busy .busy-note{display:block}
@media (max-width:700px){main{padding:.5rem}table.cards thead{display:none}table.cards tr{display:block;padding:.6rem 0;border-bottom:1px solid var(--line)}
table.cards td{display:flex;gap:.6rem;border:0;padding:.2rem .3rem}table.cards td[data-label]::before{content:attr(data-label);min-width:6.5rem;color:var(--muted);font-size:.85rem;font-weight:600}
nav .user{margin-left:0;width:100%}}
pre.console{background:#0b0e11;color:#d1e7d1;padding:.7rem;border-radius:8px;white-space:pre-wrap}.hint{color:var(--muted);font-size:.85rem}
</style></head><body>$nav<main$(if ($LiveUrl) { " data-live-url=`"$(E $LiveUrl)`"" })><h1>$(E $Title)</h1>$flash$Body</main>
<script>
// Disable the button while an action runs (no double clicks) and show what is happening.
// Only the clicked button gets the busy text. The buttons are disabled a moment later: a button that
// is already disabled when the form is sent would leave out its own value (e.g. clear=1).
document.addEventListener('submit', e => {
  if (e.defaultPrevented) return;
  const form = e.target;
  if (form.classList.contains('busy')) { e.preventDefault(); return; }
  form.classList.add('busy');
  const clicked = e.submitter;
  if (clicked && clicked.dataset.busy) clicked.textContent = clicked.dataset.busy;
  setTimeout(() => form.querySelectorAll('button').forEach(b => { b.disabled = true; }), 0);
});
// Refresh the parts marked data-live every 15 seconds, so crashes and restarts show up without reloading.
// A page with data-live-url fetches only its live parts from that URL instead of the whole page.
setInterval(async () => {
  const live = document.querySelectorAll('[data-live]');
  if (!live.length || document.hidden || document.querySelector('form.busy')) return;
  if (document.activeElement && document.activeElement.closest('[data-live]') && document.activeElement.tagName === 'INPUT') return;
  try {
    const main = document.querySelector('main');
    const r = await fetch((main && main.dataset.liveUrl) || location.href, { credentials: 'same-origin' });
    if (!r.ok || r.redirected) return;
    const doc = new DOMParser().parseFromString(await r.text(), 'text/html');
    live.forEach(el => { const fresh = doc.getElementById(el.id); if (fresh) el.replaceWith(fresh); });
  } catch (err) { /* offline: try again next time */ }
}, 15000);
</script></body></html>
"@
}

Export-ModuleMember -Function *
