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
        'Missing' { "<span class=`"hint`">Container ontbreekt: verwijder de server en maak hem opnieuw aan</span>"; break }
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

function ConvertTo-GsmPage {
    param([Parameter(Mandatory)][string]$Title, [string]$Body = '', [string]$Active = '')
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
.lead{font-size:1.02rem;margin:.2rem 0 1rem}.toolbar{display:flex;flex-wrap:wrap;gap:.5rem 1rem;align-items:center;justify-content:space-between}.toolbar .lead{margin:0}
a.button{display:inline-block;padding:.45rem .9rem;border-radius:6px;text-decoration:none;font-weight:600}a.button.primary{background:var(--accent);color:#fff}
.step h2{display:flex;align-items:center;gap:.6rem;font-size:1.15rem;margin:.2rem 0 .6rem}.num{display:inline-flex;align-items:center;justify-content:center;width:1.8rem;height:1.8rem;border-radius:50%;background:var(--accent);color:#fff;font-size:.95rem;flex:none}
.optional{font-size:.8rem;font-weight:500;color:var(--muted);border:1px solid var(--line);border-radius:999px;padding:.05rem .5rem}
.choices{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:.75rem}.choice{display:flex;flex-direction:column;gap:.25rem;margin:0;padding:.8rem .9rem .8rem 2.4rem;border:2px solid var(--line);border-radius:10px;cursor:pointer;font-weight:400;position:relative}
.choice input{position:absolute;left:.85rem;top:.95rem;width:auto}.choice-title{font-weight:700}.choice:has(input:checked){border-color:var(--accent);background:var(--bg)}
details.advanced{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:.8rem 1rem;margin:1rem 0}details.advanced summary{cursor:pointer;font-weight:600}details.advanced[open] summary{margin-bottom:.5rem}
details.danger-zone summary{color:var(--bad)}.summary{font-weight:600}button.big{padding:.6rem 1.2rem;font-size:1.05rem}
.next{padding:.7rem .9rem;border-radius:8px;margin:0 0 .8rem;border:1px solid;border-left-width:5px}.next.ok{color:var(--ok)}.next.info{color:var(--info)}.next.warn{color:var(--warn)}.next.error{color:var(--bad)}
pre.console{background:#0b0e11;color:#d1e7d1;padding:.7rem;border-radius:8px;white-space:pre-wrap}.hint{color:var(--muted);font-size:.85rem}
</style></head><body>$nav<main><h1>$(E $Title)</h1>$flash$Body</main>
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
setInterval(async () => {
  const live = document.querySelectorAll('[data-live]');
  if (!live.length || document.hidden || document.querySelector('form.busy')) return;
  if (document.activeElement && document.activeElement.closest('[data-live]') && document.activeElement.tagName === 'INPUT') return;
  try {
    const r = await fetch(location.href, { credentials: 'same-origin' });
    if (!r.ok || r.redirected) return;
    const doc = new DOMParser().parseFromString(await r.text(), 'text/html');
    live.forEach(el => { const fresh = doc.getElementById(el.id); if (fresh) el.replaceWith(fresh); });
  } catch (err) { /* offline: try again next time */ }
}, 15000);
</script></body></html>
"@
}

Export-ModuleMember -Function *
