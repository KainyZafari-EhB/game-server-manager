# HTML helpers for the web interface. No game-server logic here: pages only show what cmdlets return.

function E {
    # HTML-encode every value that goes into a page.
    param($Value)
    [System.Net.WebUtility]::HtmlEncode("$Value")
}

function Get-GsmStatusClass {
    param([string]$Status)
    switch ($Status) {
        { $_ -in 'Running', 'Healthy' } { 'ok'; break }
        { $_ -in 'Recovered', 'Starting' } { 'info'; break }
        'Stopped' { 'muted'; break }
        { $_ -in 'Unknown', 'NotReady', 'WARNING' } { 'warn'; break }
        { $_ -in 'INFO', 'DEBUG' } { 'muted'; break }
        default { 'bad' }   # Crashed, Missing, GaveUp, ERROR
    }
}

function Get-GsmCsrfFieldHtml {
    "<input type=`"hidden`" name=`"pode.csrf`" value=`"$(E (New-PodeCsrfToken))`">"
}

function Get-GsmButtonHtml {
    # A one-button form (POST) with CSRF token.
    param([string]$Action, [string]$Label, [string]$Class = '', [string]$ConfirmText)
    $onSubmit = if ($ConfirmText) { " onsubmit=`"return confirm('$(E $ConfirmText)')`"" } else { '' }
    "<form method=`"post`" action=`"$(E $Action)`" class=`"inline`"$onSubmit>$(Get-GsmCsrfFieldHtml)<button class=`"$Class`">$(E $Label)</button></form>"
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
.flash{padding:.6rem .8rem;border-radius:8px;margin:.5rem 0;border:1px solid}.flash.error{color:var(--bad);border-color:var(--bad)}.flash.info{color:var(--ok);border-color:var(--ok)}
form.inline{display:inline}button{font:inherit;padding:.35rem .7rem;border-radius:6px;border:1px solid var(--line);background:var(--bg);color:var(--text);cursor:pointer}
button.primary{background:var(--accent);border-color:var(--accent);color:#fff}button.danger{color:var(--bad);border-color:var(--bad)}button.link{border:0;background:none;color:var(--accent);padding:0 .3rem}
label{display:block;margin:.5rem 0 .2rem;font-weight:600}input,select{font:inherit;padding:.4rem;border:1px solid var(--line);border-radius:6px;background:var(--bg);color:var(--text);width:100%;max-width:360px}
input[type=checkbox]{width:auto}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:.5rem 1rem}
pre.console{background:#0b0e11;color:#d1e7d1;padding:.7rem;border-radius:8px;white-space:pre-wrap}.hint{color:var(--muted);font-size:.85rem}
</style></head><body>$nav<main><h1>$(E $Title)</h1>$flash$Body</main></body></html>
"@
}

Export-ModuleMember -Function *
