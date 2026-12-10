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
        { $_ -in 'Unknown', 'NotReady', 'Unresponsive' } { 'warn'; break }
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
        Healthy = 'Gezond'; Starting = 'Start op'; NotReady = 'Niet klaar'; GaveUp = 'Opgegeven'; Unresponsive = 'Reageert niet'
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

function Get-GsmGameFormHtml {
    <#
    .SYNOPSIS
        The add/edit form for an own game. With -GameProfile the fields are filled in (edit).
    #>
    param($GameProfile)
    $p = $GameProfile
    $edit = [bool]$p
    $ports = if ($edit) { @($p.Ports) } else { @() }
    $main = if ($ports) { $ports[0] } else { $null }
    $extra = if ($ports.Count -gt 1) { ($ports | Select-Object -Skip 1 | ForEach-Object { "$($_.Name) $($_.ContainerPort)/$($_.Protocol)" }) -join ', ' } else { '' }
    $envText = if ($edit -and $p.PSObject.Properties['Environment'] -and $p.Environment) { ($p.Environment.Keys | Sort-Object | ForEach-Object { "$_=$($p.Environment[$_])" }) -join "`n" } else { '' }
    $backup = if ($edit -and $p.PSObject.Properties['BackupPaths'] -and $p.BackupPaths) { @($p.BackupPaths) -join ', ' } else { '' }
    # A ready pattern made from plain text is shown as that text again; a real regex stays a regex.
    $ready = ''; $isRegex = $false
    if ($edit) {
        $plain = try { [regex]::Unescape($p.ReadyPattern) } catch { $null }
        if ($null -ne $plain -and [regex]::Escape($plain) -eq $p.ReadyPattern) { $ready = $plain } else { $ready = $p.ReadyPattern; $isRegex = $true }
    }
    $v = { param($x) if ($edit) { " value=`"$(E $x)`"" } else { '' } }
    $minutes = if ($edit -and $p.PSObject.Properties['StartupTimeoutSeconds']) { [math]::Ceiling($p.StartupTimeoutSeconds / 60) } else { 5 }
    $proto = if ($main) { $main.Protocol } else { 'udp' }
    $idField = if ($edit) {
        "<input type=`"hidden`" name=`"id`" value=`"$(E $p.Id)`"><input type=`"hidden`" name=`"replace`" value=`"1`"><div><label>Id</label><div>$(E $p.Id)</div></div>"
    }
    else {
        "<div><label for=`"gid`">Id</label><input id=`"gid`" name=`"id`" required pattern=`"[a-z0-9][a-z0-9-]{1,30}`" placeholder=`"valheim`"><div class=`"hint`">Kleine letters, cijfers en '-'; kan later niet meer veranderen</div></div>"
    }
    @"
<form method="post" action="/games">$(Get-GsmCsrfFieldHtml)
<div class="grid">
$idField
<div><label for="gname">Naam</label><input id="gname" name="displayName" required maxlength="60" placeholder="Valheim"$(& $v $p.DisplayName)></div>
<div><label for="gimage">Docker-image</label><input id="gimage" name="image" required placeholder="lloesche/valheim-server"$(& $v $p.Image)>
<div class="hint">Zoek op hub.docker.com naar "&lt;game&gt; server"</div></div>
<div><label for="gdata">Datamap in de container</label><input id="gdata" name="dataPath" required placeholder="/config"$(& $v $p.DataPath)>
<div class="hint">Waar de server zijn wereld bewaart (staat in de documentatie van het image)</div></div>
<div><label for="gport">Hoofdpoort</label><input id="gport" name="port" type="number" min="1" max="65535" required$(if ($main) { " value=`"$(E $main.ContainerPort)`"" })></div>
<div><label for="gproto">Protocol</label><select id="gproto" name="protocol">$(('udp', 'tcp' | ForEach-Object { "<option$(if ($_ -eq $proto) { ' selected' })>$_</option>" }) -join '')</select></div>
<div><label for="gextra">Extra poorten (optioneel)</label><input id="gextra" name="extraPorts" placeholder="query 2457/udp, rcon 25575/tcp" value="$(E $extra)"></div>
<div><label for="gready">Klaar-regel in de log</label><input id="gready" name="ready" required maxlength="200" placeholder="Game server connected" value="$(E $ready)">
<div class="hint">Tekst die de server logt als spelers kunnen verbinden. Niet zeker? Gebruik na het opslaan "Testen": je ziet dan de log.</div>
<label><input type="checkbox" name="readyIsRegex" value="1"$(if ($isRegex) { ' checked' })> Is een reguliere expressie</label></div>
<div><label for="gmem">Minimum RAM (GB)</label><input id="gmem" name="minMemory" type="number" min="1" max="256" value="$(if ($edit) { E $p.MinResources.MemoryGB } else { 2 })"></div>
<div><label for="gcpu">Minimum CPU-cores</label><input id="gcpu" name="minCpu" type="number" min="1" max="64" value="$(if ($edit) { E $p.MinResources.CpuCores } else { 1 })"></div>
<div><label for="gdisk">Minimum schijf (GB)</label><input id="gdisk" name="minDisk" type="number" min="1" max="2048" value="$(if ($edit) { E $p.MinResources.DiskGB } else { 5 })"></div>
<div><label for="gstart">Maximale opstarttijd (minuten)</label><input id="gstart" name="startupMinutes" type="number" min="1" max="120" value="$minutes">
<div class="hint">Daarna meldt de monitor "niet klaar"</div></div>
<div><label for="gdesc">Korte beschrijving (optioneel)</label><input id="gdesc" name="description" maxlength="300" placeholder="Wat spelers nodig hebben"$(if ($edit -and $p.PSObject.Properties['Description']) { " value=`"$(E $p.Description)`"" })></div>
<div><label for="gjoin">Hoe spelers verbinden (optioneel)</label><input id="gjoin" name="joinHint" maxlength="500" placeholder="Join Game, dan het adres en de poort"$(if ($edit -and $p.PSObject.Properties['JoinHint']) { " value=`"$(E $p.JoinHint)`"" })></div>
<div><label for="gbackup">Back-up van (optioneel)</label><input id="gbackup" name="backupPaths" placeholder="leeg = de hele datamap" value="$(E $backup)"></div>
</div>
<label for="genv">Omgevingsvariabelen (optioneel, &eacute;&eacute;n NAAM=waarde per regel)</label><textarea id="genv" name="environment" placeholder="SERVER_NAME=Vrienden">$(E $envText)</textarea>
<p><button class="primary">$(if ($edit) { 'Opslaan' } else { 'Game toevoegen' })</button></p>
</form>
"@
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

function Get-GsmActionHtml {
    <#
    .SYNOPSIS
        The "Acties" buttons of a server: one small form per action, grouped (Spelers, Wereld, ...).
    .DESCRIPTION
        Actions without fields become a row of plain buttons. Catalog fields get a suggestion list
        (<datalist>) with "Name (ID)", so typing a few letters is enough. All player fields share
        one value (see the script in the page), so a player name only has to be typed once.
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [object[]]$Actions = @(),
        [hashtable]$Catalogs = @{},
        [bool]$Running = $true
    )
    $n = [uri]::EscapeDataString($Name)
    $off = if ($Running) { '' } else { ' disabled' }
    function Get-Opt($o, $k) { if ($o -is [System.Collections.IDictionary]) { $o[$k] } elseif ($o -and $o.PSObject.Properties[$k]) { $o.PSObject.Properties[$k].Value } }
    $html = foreach ($group in @($Actions | ForEach-Object { $_.Group } | Select-Object -Unique)) {
        $inGroup = @($Actions | Where-Object { $_.Group -eq $group })
        $plain = foreach ($a in @($inGroup | Where-Object { -not $_.Fields.Count })) {
            $dis = if (-not $a.Available) { ' disabled' } else { $off }
            "<form method=`"post`" action=`"/servers/$n/action`" class=`"inline`">$(Get-GsmCsrfFieldHtml)<input type=`"hidden`" name=`"action`" value=`"$(E $a.Id)`">" +
            "<button title=`"$(E $a.Description)`" data-busy=`"Bezig...`"$dis>$(E $a.Label)</button></form>"
        }
        $cards = foreach ($a in @($inGroup | Where-Object { $_.Fields.Count })) {
            $dis = if (-not $a.Available) { ' disabled' } else { $off }
            $confirm = if ($a.Confirm) { " onsubmit=`"return confirm('$(E $a.Confirm)')`"" } else { '' }
            $fields = foreach ($f in $a.Fields) {
                $id = "f-$($a.Id)-$($f.Name)"; $fname = "f_$($f.Name)"; $label = E (Get-Opt $f 'Label')
                $def = Get-Opt $f 'Default'; $min = Get-Opt $f 'Min'; $max = Get-Opt $f 'Max'
                $value = if ($null -ne $def) { " value=`"$(E $def)`"" } else { '' }
                $range = ''
                if ($null -ne $min) { $range += ' min="' + $min + '"' }
                if ($null -ne $max) { $range += ' max="' + $max + '"' }
                $maxLength = if ($max) { $max } else { 64 }
                $control = switch (Get-Opt $f 'Type') {
                    'player' {
                        $ph = Get-Opt $f 'Placeholder'
                        if (-not $ph) { $ph = 'naam of Steam ID' }
                        "<input id=`"$id`" name=`"$fname`" class=`"player`" required maxlength=`"64`" autocomplete=`"off`" placeholder=`"$(E $ph)`">"
                    }
                    'number' { "<input id=`"$id`" name=`"$fname`" type=`"number`" required$range$value>" }
                    'choice' {
                        $opts = (@(Get-Opt $f 'Options') | ForEach-Object { "<option value=`"$(E (Get-Opt $_ 'Value'))`">$(E (Get-Opt $_ 'Label'))</option>" }) -join ''
                        "<select id=`"$id`" name=`"$fname`">$opts</select>"
                    }
                    'catalog' {
                        $cat = Get-Opt $f 'Catalog'
                        $list = if ($Catalogs[$cat]) { " list=`"cat-$(E $cat)`"" } else { '' }
                        "<input id=`"$id`" name=`"$fname`" required maxlength=`"120`" autocomplete=`"off`" placeholder=`"typ een paar letters`"$list>"
                    }
                    default {
                        # Suggestions: a list under the field (any other text can still be typed).
                        $sug = @(Get-Opt $f 'Suggestions')
                        $list = ''; $dl = ''
                        if ($sug.Count -and $sug[0]) {
                            $list = " list=`"sug-$id`" autocomplete=`"off`""
                            $opts = ($sug | ForEach-Object { '<option value="' + (E $_) + '">' }) -join ''
                            $dl = "<datalist id=`"sug-$id`">$opts</datalist>"
                        }
                        $ph = Get-Opt $f 'Placeholder'
                        $phAttr = if ($ph) { " placeholder=`"$(E $ph)`"" } else { '' }
                        "<input id=`"$id`" name=`"$fname`" required maxlength=`"$maxLength`"$value$list$phAttr>$dl"
                    }
                }
                "<div><label for=`"$id`">$label</label>$control</div>"
            }
            $why = if (-not $a.Available) { "<div class=`"hint warn`">$(E $a.Reason)</div>" } else { '' }
            "<form method=`"post`" action=`"/servers/$n/action`" class=`"action-card`"$confirm>$(Get-GsmCsrfFieldHtml)<input type=`"hidden`" name=`"action`" value=`"$(E $a.Id)`">" +
            "<fieldset$dis><div class=`"action-title`">$(E $a.Label)</div><div class=`"hint`">$(E $a.Description)</div>$($fields -join '')$why" +
            "<button class=`"primary`" data-busy=`"Bezig...`">$(E $a.Label)</button></fieldset></form>"
        }
        $row = if ($plain) { "<div class=`"actions`">$($plain -join '')</div>" } else { '' }
        $grid = if ($cards) { "<div class=`"action-grid`">$($cards -join '')</div>" } else { '' }
        # Beheer (kick, ban, admin) is folded away: used less often and the riskiest buttons.
        $open = if ($group -eq 'Beheer') { '' } else { ' open' }
        "<details class=`"action-group`"$open><summary>$(E $group)</summary>$row$grid</details>"
    }
    $lists = foreach ($c in $Catalogs.Keys) {
        $opts = (@($Catalogs[$c]) | ForEach-Object { $v = if ($_.Id) { "$($_.Name) ($($_.Id))" } else { $_.Name }; "<option value=`"$(E $v)`">" }) -join ''
        "<datalist id=`"cat-$(E $c)`">$opts</datalist>"
    }
    ($html -join '') + ($lists -join '')
}

function Get-GsmPortUser {
    <#
    .SYNOPSIS
        Which local addresses already answer on a TCP port (127.0.0.1 and ::1), before the web
        interface starts. Another program on ::1 (e.g. Steam on 8080) would otherwise catch
        "localhost" in the browser and show its own 404 page.
    #>
    param([Parameter(Mandatory)][int]$Port, [int]$TimeoutMilliseconds = 300)
    foreach ($ip in [System.Net.IPAddress]::Loopback, [System.Net.IPAddress]::IPv6Loopback) {
        $client = [System.Net.Sockets.TcpClient]::new($ip.AddressFamily)
        try {
            if ($client.ConnectAsync($ip, $Port).Wait($TimeoutMilliseconds) -and $client.Connected) { "$ip" }
        }
        catch { Write-Verbose "$ip niet bereikbaar op $Port" }
        finally { $client.Dispose() }
    }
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
        $links = [ordered]@{ '/' = 'Start'; '/servers' = 'Servers'; '/servers/new' = 'Nieuwe server'; '/games' = 'Games'; '/hosts' = 'Hosts'; '/logs' = 'Logs'; '/reports' = 'Rapporten'; '/notifications' = 'Meldingen' }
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
.tiles{display:grid;grid-template-columns:repeat(3,1fr);gap:.6rem;margin-bottom:1rem}.tile{display:flex;flex-direction:column;align-items:center;padding:.7rem .4rem;border:1px solid var(--line);border-radius:10px;color:var(--text);text-decoration:none;background:var(--bg)}.tile b{font-size:1.8rem;line-height:1.1}.tile span{color:var(--muted);font-size:.85rem}.tile.bad{border-color:var(--bad)}.tile.bad b{color:var(--bad)}.cardgrid{display:grid;grid-template-columns:repeat(auto-fill,minmax(250px,1fr));gap:.7rem}.card{border:1px solid var(--line);border-radius:10px;padding:.7rem;display:flex;flex-direction:column;gap:.35rem}.card-head{display:flex;justify-content:space-between;align-items:center;gap:.5rem}.card .actions button{padding:.55rem .9rem}.card a.more{font-size:.85rem}ul.quick{list-style:none;padding:0;margin:0}ul.quick li{padding:.55rem 0;border-bottom:1px solid var(--line)}ul.quick li:last-child{border:0}#aandacht ul{margin:.3rem 0 0;padding-left:1.1rem}code.big{font-size:1.1rem;user-select:all}.lead{font-size:1.02rem;margin:.2rem 0 1rem}code{overflow-wrap:break-word}a{overflow-wrap:anywhere}.guide code,.guide a{overflow-wrap:anywhere}td code{white-space:nowrap}td,th{overflow-wrap:break-word}pre{white-space:pre-wrap;overflow-wrap:anywhere}.guide{line-height:1.55;max-width:900px}.guide-own{max-width:900px;box-sizing:border-box}.guide p,.guide li{max-width:72ch}.guide h2{margin-top:1.6rem;border-top:1px solid var(--line);padding-top:1rem}.guide h3{margin-top:1.2rem}.guide li{margin:.25rem 0}.guide table{margin:.6rem 0}.guide img{max-width:100%}.guide-own{border:1px solid var(--accent);border-radius:8px;padding:.5rem .8rem;margin:.5rem 0}@media (max-width:700px){th,td{padding:.4rem .35rem}tr>th:first-child{width:32%}td code{font-size:.85em}}@media (max-width:700px){.guide table,.guide tbody,.guide tr,.guide th,.guide td{display:block;width:100%}.guide thead{display:none}.guide tr{border-bottom:1px solid var(--line);padding:.45rem 0}.guide td{border:0;padding:.1rem 0}.guide td:first-child{font-weight:600}.guide td code{white-space:normal}.guide td[data-label]:not(:first-child)::before{content:attr(data-label) ': ';color:var(--muted);font-weight:400}}.toolbar{display:flex;flex-wrap:wrap;gap:.5rem 1rem;align-items:center;justify-content:space-between}.toolbar .lead{margin:0}
a.button{display:inline-block;padding:.45rem .9rem;border-radius:6px;text-decoration:none;font-weight:600}a.button.primary{background:var(--accent);color:#fff}
.step h2{display:flex;align-items:center;gap:.6rem;font-size:1.15rem;margin:.2rem 0 .6rem}.num{display:inline-flex;align-items:center;justify-content:center;width:1.8rem;height:1.8rem;border-radius:50%;background:var(--accent);color:#fff;font-size:.95rem;flex:none}
.optional{font-size:.8rem;font-weight:500;color:var(--muted);border:1px solid var(--line);border-radius:999px;padding:.05rem .5rem}
.choices{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:.75rem}.choice{display:flex;flex-direction:column;gap:.25rem;margin:0;padding:.8rem .9rem .8rem 2.4rem;border:2px solid var(--line);border-radius:10px;cursor:pointer;font-weight:400;position:relative}
.choice input{position:absolute;left:.85rem;top:.95rem;width:auto}.choice-title{font-weight:700}.choice:has(input:checked){border-color:var(--accent);background:var(--bg)}
details.advanced{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:.8rem 1rem;margin:1rem 0}details.advanced summary{cursor:pointer;font-weight:600}details.advanced[open] summary{margin-bottom:.5rem}
details.danger-zone summary{color:var(--bad)}.summary{font-weight:600}button.big{padding:.6rem 1.2rem;font-size:1.05rem}
.next{padding:.7rem .9rem;border-radius:8px;margin:0 0 .8rem;border:1px solid;border-left-width:5px}.next.ok{color:var(--ok)}.next.info{color:var(--info)}.next.warn{color:var(--warn)}.next.error{color:var(--bad)}
.action-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(250px,1fr));gap:.75rem}.action-card{border:1px solid var(--line);border-radius:10px;padding:.7rem .8rem;background:var(--bg)}
.action-card fieldset{border:0;padding:0;margin:0;min-width:0}.action-card label{font-size:.85rem;margin:.4rem 0 .15rem}.action-card input,.action-card select{background:var(--card);max-width:none}.action-card button{margin-top:.6rem}.memory-form{margin:.4rem 0 1rem}.memory-row{display:flex;gap:.5rem;flex-wrap:wrap;align-items:center}.memory-row input{width:7rem}.memory-row button{margin:0}
.combo{position:relative;max-width:360px}.action-card .combo{max-width:none}.combo input{padding-right:2.4rem}
.combo .combo-toggle{position:absolute;right:1px;top:1px;bottom:1px;width:2.2rem;margin:0;padding:0;border:0;border-radius:0 6px 6px 0;background:none;color:var(--muted);font-size:1rem;cursor:pointer}
.combo-list{position:absolute;z-index:20;left:0;right:0;top:100%;margin:.2rem 0 0;padding:.25rem;list-style:none;max-height:16rem;overflow-y:auto;overscroll-behavior:contain;background:var(--card);border:1px solid var(--line);border-radius:8px;box-shadow:0 8px 22px rgba(0,0,0,.18)}
.combo-list li{display:flex;justify-content:space-between;align-items:baseline;gap:.6rem;padding:.5rem .55rem;border-radius:6px;cursor:pointer}
.combo-list li small{color:var(--muted);font-size:.78rem;overflow-wrap:break-word;text-align:right;min-width:0}
.combo-list li.active,.combo-list li:hover{background:color-mix(in srgb,var(--accent) 14%,var(--card))}
.combo-list li.combo-note{color:var(--muted);font-size:.82rem;cursor:default;background:none}
.action-title{font-weight:700}fieldset:disabled{opacity:.55}details.action-group{margin:.9rem 0}details.action-group>summary{cursor:pointer;font-weight:700;margin-bottom:.5rem}ul.players{list-style:none;padding:0;display:flex;flex-wrap:wrap;gap:.4rem}ul.players li{border:1px solid var(--line);border-radius:999px;padding:.15rem .3rem .15rem .7rem;display:flex;align-items:center;gap:.3rem}.cheats{display:flex;flex-wrap:wrap;gap:.5rem 1rem;align-items:center;padding:.6rem .8rem;border:1px dashed var(--line);border-radius:8px}
pre.console{background:#0b0e11;color:#d1e7d1;padding:.7rem;border-radius:8px;white-space:pre-wrap}pre.live{height:22rem;overflow-y:auto;font-size:.82rem;margin:.4rem 0}pre.live .time{color:#7c8a96}
.live-head{display:flex;flex-wrap:wrap;gap:.3rem 1rem;align-items:center}label.inline-check{display:inline-flex;gap:.3rem;align-items:center;font-weight:400;margin:0 0 0 auto}label.inline-check.left{margin:0}.charts{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(320px,100%),1fr));gap:1rem}figure.chart{margin:0}figure.chart figcaption{font-weight:700;margin-bottom:.3rem}
.chart-box{position:relative}.chart svg{width:100%;height:auto;display:block;overflow:visible}.chart svg:focus{outline:2px solid var(--accent);outline-offset:2px}
.chart .grid{stroke:var(--line);stroke-width:1}.chart .ylab{fill:var(--muted);font-size:11px;text-anchor:end;dominant-baseline:middle}.chart .xlab{fill:var(--muted);font-size:11px}
.chart .line{fill:none;stroke:var(--accent);stroke-width:2;stroke-linejoin:round;stroke-linecap:round}.chart .cross{stroke:var(--muted);stroke-width:1}.chart .dot{fill:var(--accent);stroke:var(--card);stroke-width:2}
.chart .tip{position:absolute;top:0;transform:translateX(-50%);background:var(--card);border:1px solid var(--line);border-radius:6px;padding:.2rem .5rem;font-size:.82rem;white-space:nowrap;pointer-events:none}
nav.periods{display:flex;gap:.25rem;padding:0;background:none;border:0;margin:.3rem 0 .8rem}nav.periods a{padding:.25rem .6rem;border:1px solid var(--line);border-radius:999px;color:var(--text);text-decoration:none;font-size:.85rem}nav.periods a.active{background:var(--accent);border-color:var(--accent);color:#fff}.checks{display:grid;grid-template-columns:repeat(auto-fill,minmax(280px,1fr));gap:.2rem 1rem}.hint{color:var(--muted);font-size:.85rem}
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
// Search list under fields with a list of names (items, vehicles): type a few letters and tap one.
// Replaces the browser's own <datalist>, which phones show badly or not at all. Without JavaScript the
// datalist stays, and any name can always be typed.
document.querySelectorAll('input[list]').forEach(input => {
  const source = document.getElementById(input.getAttribute('list'));
  if (!source) return;
  const all = [...source.options].map(o => {
    const m = o.value.match(/^(.*) \(([^()]+)\)$/);
    return { value: o.value, name: m ? m[1] : o.value, id: m ? m[2] : '', key: o.value.toLowerCase() };
  });
  input.removeAttribute('list');
  const wrap = document.createElement('div');
  wrap.className = 'combo';
  input.parentNode.insertBefore(wrap, input);
  wrap.appendChild(input);
  const toggle = document.createElement('button');
  toggle.type = 'button'; toggle.className = 'combo-toggle'; toggle.tabIndex = -1;
  toggle.setAttribute('aria-label', 'Toon de lijst'); toggle.textContent = '▾';
  const list = document.createElement('ul');
  list.className = 'combo-list'; list.id = input.id + '-list'; list.setAttribute('role', 'listbox'); list.hidden = true;
  wrap.append(toggle, list);
  input.setAttribute('role', 'combobox'); input.setAttribute('aria-autocomplete', 'list');
  input.setAttribute('aria-expanded', 'false'); input.setAttribute('aria-controls', list.id);
  let shown = [], active = -1;
  const max = 80;
  function note(text) { const li = document.createElement('li'); li.className = 'combo-note'; li.textContent = text; return li; }
  function show(on) {
    list.hidden = !on;
    input.setAttribute('aria-expanded', on ? 'true' : 'false');
    if (!on) { active = -1; input.removeAttribute('aria-activedescendant'); }
  }
  function render() {
    const terms = input.value.toLowerCase().split(/\s+/).filter(Boolean);
    let hits = terms.length ? all.filter(e => terms.every(t => e.key.includes(t))) : all;
    if (terms.length) {
      // First the exact name, then names that start with what was typed, then IDs that do; the rest
      // keeps its alphabetical order.
      const start = terms.join(' ');
      const rank = e => { const n = e.name.toLowerCase(); return n === start ? 0 : n.startsWith(start) ? 1 : e.id.toLowerCase().startsWith(start) ? 2 : 3; };
      hits = hits.map((e, i) => [rank(e), i, e]).sort((a, b) => a[0] - b[0] || a[1] - b[1]).map(x => x[2]);
    }
    shown = hits.slice(0, max);
    active = -1;
    list.replaceChildren(...shown.map((e, i) => {
      const li = document.createElement('li');
      li.id = list.id + '-' + i; li.setAttribute('role', 'option');
      const name = document.createElement('span'); name.textContent = e.name; li.append(name);
      // A long ID only wraps after an underscore, not in the middle of a word.
      if (e.id) { const id = document.createElement('small'); id.textContent = e.id.replace(/_/g, '_\u200B'); li.append(id); }
      li.addEventListener('mousedown', ev => ev.preventDefault());   // keep the focus in the field
      li.addEventListener('click', () => choose(i));
      return li;
    }));
    if (!hits.length) list.append(note('Niets gevonden. Je kan de naam ook gewoon intypen.'));
    else if (hits.length > max) list.append(note((hits.length - max) + ' meer: typ verder om te zoeken.'));
    show(true);
  }
  function choose(i) { input.value = shown[i].value; show(false); }
  function move(step) {
    if (list.hidden) render();
    if (!shown.length) return;
    active = (active + step + shown.length) % shown.length;
    [...list.children].forEach((li, i) => li.classList.toggle('active', i === active));
    const li = list.children[active];
    input.setAttribute('aria-activedescendant', li.id);
    li.scrollIntoView({ block: 'nearest' });
  }
  input.addEventListener('input', render);
  input.addEventListener('focus', render);
  input.addEventListener('keydown', e => {
    if (e.key === 'ArrowDown') { e.preventDefault(); move(1); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); move(-1); }
    else if (e.key === 'Enter' && !list.hidden && active >= 0) { e.preventDefault(); choose(active); }
    else if (e.key === 'Escape' && !list.hidden) { e.preventDefault(); show(false); }
  });
  input.addEventListener('blur', () => setTimeout(() => show(false), 200));
  toggle.addEventListener('mousedown', e => e.preventDefault());
  toggle.addEventListener('click', () => { if (list.hidden) { input.focus(); render(); } else show(false); });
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

function Get-GsmWhitelistHtml {
    <#
    .SYNOPSIS
        The "Wie mag erop?" section of a server page: whitelist on/off and the players on it.
    #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Whitelist, [bool]$Running)
    $n = [uri]::EscapeDataString($Name)
    $csrf = Get-GsmCsrfFieldHtml
    $state = switch ($Whitelist.Enabled) {
        $true { '<span class="badge ok">Aan</span> Alleen spelers op de lijst kunnen erop.' }
        $false { '<span class="badge warn">Uit</span> Iedereen die het adres kent, kan erop.' }
        default { '<span class="badge muted">Onbekend</span> De server is nog nooit gestart.' }
    }
    $disabled = if ($Running) { '' } else { ' disabled' }
    $toggle = if ($Whitelist.Enabled -eq $true) { "<button name=`"op`" value=`"off`"$disabled data-busy=`"Uitzetten...`">Whitelist uitzetten</button>" }
              else { "<button name=`"op`" value=`"on`" class=`"primary`"$disabled data-busy=`"Aanzetten...`">Whitelist aanzetten</button>" }
    $rows = foreach ($p in @($Whitelist.Players)) {
        $remove = "<form method=`"post`" action=`"/servers/$n/whitelist`" class=`"inline`">$csrf<input type=`"hidden`" name=`"player`" value=`"$(E $p)`">" +
            "<button name=`"op`" value=`"remove`" class=`"link`"$disabled>Verwijderen</button></form>"
        "<li><span>$(E $p)</span> $remove</li>"
    }
    $list = if ($rows) { "<ul class=`"players`">$($rows -join '')</ul>" } else { '<p class="muted">Nog niemand op de lijst.</p>' }
    $note = if ($Running) { '' } else { '<div class="next info"><b>De server staat uit.</b> Je ziet de lijst wel, maar aanpassen kan pas als hij draait (Minecraft zoekt de naam op).</div>' }
    @"
<section id="whitelist"><h2>Wie mag erop?</h2>
<p class="hint">Minecraft heeft geen serverwachtwoord. Zet de whitelist aan en voeg de Minecraft-namen van je spelers toe: dan kan niemand anders erop.</p>$note
<form method="post" action="/servers/$n/whitelist" class="cheats">$csrf<span><b>Whitelist</b> $state</span>$toggle</form>
$list
<form method="post" action="/servers/$n/whitelist">$csrf<label for="wl-player">Speler toevoegen</label>
<input id="wl-player" name="player" placeholder="Minecraft-naam" pattern="[A-Za-z0-9_]{3,16}" maxlength="16" required title="3 tot 16 letters, cijfers of _"$disabled>
<button name="op" value="add"$disabled data-busy="Toevoegen...">Toevoegen</button></form></section>
"@
}

function ConvertTo-GsmOutputJson {
    <#
    .SYNOPSIS
        The answer of /servers/<name>/output: the new lines and the stamp to ask from next time.
    #>
    param([object[]]$Lines = @(), [string]$After)
    $next = if ($Lines.Count) { $Lines[-1].Stamp } else { $After }
    @{
        lines = @($Lines | ForEach-Object { @{ time = $_.Time.ToString('HH:mm:ss'); text = $_.Text } })
        after = "$next"
    }
}

function Get-GsmLiveOutputHtml {
    <#
    .SYNOPSIS
        The live output box of the console. While the console is open, the page asks every
        2 seconds for new lines and adds them; it scrolls along unless you scrolled up.
    #>
    param([Parameter(Mandatory)][string]$Name)
    $n = [uri]::EscapeDataString($Name)
    @"
<div class="live-head"><b>Live output</b> <span class="hint" id="liveState">wordt geladen zodra de console open is</span>
<label class="inline-check"><input type="checkbox" id="livePause"> Pauzeren</label></div>
<pre class="console live" id="liveOutput" data-src="/servers/$n/output" aria-live="polite"></pre>
<script>
(function () {
  const box = document.getElementById('liveOutput'), state = document.getElementById('liveState');
  const pause = document.getElementById('livePause'), panel = document.getElementById('console');
  let after = '', busy = false, max = 500;
  if (location.hash === '#console') panel.open = true;
  async function poll() {
    if (busy || !panel.open || pause.checked || document.hidden) return;
    busy = true;
    try {
      const r = await fetch(box.dataset.src + (after ? '?after=' + encodeURIComponent(after) : ''), { credentials: 'same-origin' });
      const data = await r.json();
      if (!r.ok) { state.textContent = data.error || 'Output niet beschikbaar'; return; }
      const atEnd = box.scrollTop + box.clientHeight >= box.scrollHeight - 20;
      for (const l of data.lines) {
        const row = document.createElement('div');
        const t = document.createElement('span'); t.className = 'time'; t.textContent = l.time + ' ';
        row.append(t, document.createTextNode(l.text)); box.append(row);
      }
      while (box.childElementCount > max) box.firstElementChild.remove();
      after = data.after;
      state.textContent = 'bijgewerkt om ' + new Date().toLocaleTimeString();
      if (atEnd) box.scrollTop = box.scrollHeight;
    } catch (e) { state.textContent = 'Geen verbinding, opnieuw proberen...'; }
    finally { busy = false; }
  }
  panel.addEventListener('toggle', poll);
  setInterval(poll, 2000);
})();
</script>
"@
}

function Get-GsmWebProperty {
    # A property that may be missing (old server files, objects or hashtables), without errors under StrictMode.
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { return $Object[$Name] }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { $p.Value } else { $null }
}

function Get-GsmUpdateHtml {
    <#
    .SYNOPSIS
        The "Versie" section of a server page: is there a newer version, the last update, and the
        buttons to check now and to update (which restarts the server).
    #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Image, $LastUpdate, $UpdateCheck, [switch]$Running)
    $n = [uri]::EscapeDataString($Name)
    $state = '<p class="hint">Nog niet gecontroleerd. Dat gebeurt vanzelf als de server gestart en klaar is, of nu met <b>Nu controleren</b>.</p>'
    if ($UpdateCheck) {
        $when = E ([datetime]$UpdateCheck.At).ToString('dd/MM HH:mm')
        $items = @()
        $game = Get-GsmWebProperty $UpdateCheck 'Game'
        $img = Get-GsmWebProperty $UpdateCheck 'Image'
        if ($game -and $game.Available) { $items += "Nieuwe spelversie: Steam build <code>$(E $game.Latest)</code> (nu <code>$(E $game.Installed)</code>)" }
        elseif ($game -and $game.Failed) { $items += "De spelupdate bij het starten is mislukt: build <code>$(E $game.Installed)</code>, nieuwste <code>$(E $game.Latest)</code>" }
        if ($img -and $img.Available) { $items += "Nieuwe Docker-image voor <code>$(E $Image)</code>" }
        $state = if ($UpdateCheck.Available) {
            "<div class=`"flash warn`"><b>Er is een nieuwe versie beschikbaar.</b><ul>$(($items | ForEach-Object { "<li>$_</li>" }) -join '')</ul><div class=`"hint`">Gecontroleerd op $when. Klik op <b>Bijwerken en herstarten</b> om hem te installeren.</div></div>"
        }
        else {
            $build = if ($game -and $game.Installed) { " (Steam build <code>$(E $game.Installed)</code>)" } else { '' }
            $errors = @((Get-GsmWebProperty $img 'Error'), (Get-GsmWebProperty $game 'Error')) | Where-Object { $_ }
            $err = if ($errors) { "<div class=`"hint`">Niet alles kon gecontroleerd worden: $(E ($errors -join '; '))</div>" } else { '' }
            "<p><span class=`"badge ok`">Nieuwste versie</span> Gecontroleerd op $when$build.</p>$err"
        }
    }
    $last = ''
    if ($LastUpdate) {
        $at = E ([datetime]$LastUpdate.At).ToString('dd/MM/yyyy HH:mm')
        $err = Get-GsmWebProperty $LastUpdate 'Error'
        $last = switch ($LastUpdate.Result) {
            'Success' { "<p class=`"hint`">Laatst bijgewerkt op $at.</p>" }
            'RolledBack' { "<div class=`"flash error`">De update van $at werkte niet en is teruggezet: $(E $err)</div>" }
            default { "<div class=`"flash error`">De update van $at is mislukt: $(E $err)</div>" }
        }
    }
    $confirm = if ($Running) { 'De server wordt gestopt, bijgewerkt en opnieuw gestart. Spelers die nu online zijn, verliezen even de verbinding. Doorgaan?' }
               else { 'De server wordt even gestart om bij te werken en daarna weer gestopt. Doorgaan?' }
    $class = if ($UpdateCheck -and $UpdateCheck.Available) { 'primary' } else { '' }
    $update = Get-GsmButtonHtml -Action "/servers/$n/update" -Label 'Bijwerken en herstarten' -Class $class -Busy 'Bijwerken... (dit kan enkele minuten duren)' -ConfirmText $confirm
    $check = Get-GsmButtonHtml -Action "/servers/$n/update-check" -Label 'Nu controleren' -Busy 'Controleren...'
    @"
<section id="versie"><h2>Versie</h2>
<p class="hint">De server draait op <code>$(E $Image)</code>. <b>Bijwerken en herstarten</b> haalt de nieuwste versie op, maakt eerst een back-up en start de server opnieuw, ook als hij nu draait.
Start een nieuwe image niet, dan worden de vorige versie en de wereld van voor de update vanzelf teruggezet.</p>
$state$last<div class="actions">$update $check</div></section>
"@
}

function Get-GsmBackupCopyHtml {
    <#
    .SYNOPSIS
        The "Kopie op een andere computer" part of the back-up section: which host gets a copy of
        every back-up, a button to copy now, and the copies there (to get one back).
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [string[]]$OtherHosts = @(),
        [string]$CopyTo,
        [object[]]$Copies = @(),
        [string]$CopiesError
    )
    $n = [uri]::EscapeDataString($Name)
    if (-not $OtherHosts) {
        return '<p class="hint">Een kopie op een andere computer kan pas als er een tweede host is (pagina <b>Hosts</b>).</p>'
    }
    $options = '<option value="">Geen kopie</option>' + (($OtherHosts | ForEach-Object {
        $sel = if ($_ -eq $CopyTo) { ' selected' } else { '' }
        "<option value=`"$(E $_)`"$sel>$(E $_)</option>"
    }) -join '')
    $setting = "<form method=`"post`" action=`"/servers/$n/backup-copy`">$(Get-GsmCsrfFieldHtml)<label for=`"copyTo`">Elke back-up ook bewaren op</label> " +
        "<select id=`"copyTo`" name=`"copyTo`">$options</select> <button>Opslaan</button></form>"
    if (-not $CopyTo) {
        return "<h3>Kopie op een andere computer</h3><p class=`"hint`">Gaat de computer van deze server stuk, dan zijn de back-ups daarop ook weg. Kies een andere host die van elke back-up een kopie bewaart.</p>$setting"
    }
    $now = Get-GsmButtonHtml -Action "/servers/$n/backup-copy-now" -Label "Nieuwste back-up nu kopiëren" -Busy 'Kopiëren...'
    $rows = foreach ($c in $Copies) {
        $restore = "<form method=`"post`" action=`"/servers/$n/restore`" class=`"inline`" onsubmit=`"return confirm('De huidige wereld wordt vervangen door deze kopie. Doorgaan?')`">$(Get-GsmCsrfFieldHtml)" +
            "<input type=`"hidden`" name=`"backup`" value=`"$(E $c.Name)`"><input type=`"hidden`" name=`"fromHost`" value=`"$(E $CopyTo)`"><button data-busy=`"Terughalen...`">Terughalen</button></form>"
        "<tr><td data-label=`"Gemaakt`">$(E $c.CreatedAt.ToString('yyyy-MM-dd HH:mm:ss'))</td><td data-label=`"Soort`">$(E $c.Label)</td><td data-label=`"Grootte`">$(E $c.SizeMB) MB</td><td>$restore</td></tr>"
    }
    if ($CopiesError) { $rows = "<tr><td colspan=`"4`" class=`"bad`">Host '$(E $CopyTo)' niet bereikbaar: $(E $CopiesError)</td></tr>" }
    elseif (-not $rows) { $rows = '<tr><td colspan="4" class="muted">Nog geen kopieën.</td></tr>' }
    @"
<h3 id="kopie">Kopie op $(E $CopyTo)</h3>
<p class="hint">Elke automatische back-up gaat ook naar <b>$(E $CopyTo)</b>. Is deze computer stuk of zijn de back-ups hier weg, haal er dan een terug met <b>Terughalen</b>.</p>
$setting<p>$now</p>
<table class="cards"><thead><tr><th>Gemaakt</th><th>Soort</th><th>Grootte</th><th></th></tr></thead><tbody>$($rows -join '')</tbody></table>
"@
}

function Get-GsmMoveHtml {
    <#
    .SYNOPSIS
        "Naar een andere computer verplaatsen": choose the destination host; asks first.
    #>
    param([Parameter(Mandatory)][string]$Name, [string[]]$OtherHosts = @())
    $n = [uri]::EscapeDataString($Name)
    $inner = if (-not $OtherHosts) {
        '<p class="hint">Verplaatsen kan pas als er een tweede host is (pagina <b>Hosts</b>).</p>'
    }
    else {
        $options = ($OtherHosts | ForEach-Object { "<option value=`"$(E $_)`">$(E $_)</option>" }) -join ''
        "<p class=`"hint`">De server wordt gestopt, de wereld gaat mee (eerst een back-up), en hij start op de andere computer. Pas als hij daar klaar is, wordt hij hier verwijderd; lukt het niet, dan blijft alles hier. Spelers moeten daarna het nieuwe adres gebruiken.</p>" +
        "<form method=`"post`" action=`"/servers/$n/move`" onsubmit=`"return confirm('Server $(E $Name) verplaatsen? Hij is een paar minuten niet bereikbaar.')`">$(Get-GsmCsrfFieldHtml)" +
        "<label for=`"destination`">Naar</label> <select id=`"destination`" name=`"destination`">$options</select> <button data-busy=`"Verplaatsen... (dit kan enkele minuten duren)`">Verplaatsen</button></form>"
    }
    "<details class=`"advanced`" id=`"verplaatsen`"><summary>Naar een andere computer verplaatsen</summary>$inner</details>"
}

function Get-GsmHomeHtml {
    <#
    .SYNOPSIS
        The start page: counters, servers that need attention, every server as a card with its
        main buttons, the latest warnings, and links to what is needed most.
    #>
    param(
        [object[]]$Servers = @(),
        [hashtable]$GameNames = @{},
        [object[]]$Events = @()
    )
    $problemStatus = 'Crashed', 'Unresponsive', 'Missing', 'Unknown'
    $running = @($Servers | Where-Object Status -in 'Running', 'Recovered').Count
    $problems = @($Servers | Where-Object Status -in $problemStatus)
    $stopped = $Servers.Count - $running - $problems.Count

    $tiles = "<div class=`"tiles`">" +
        "<a class=`"tile`" href=`"/servers`"><b>$running</b><span>draaien</span></a>" +
        "<a class=`"tile`" href=`"/servers`"><b>$stopped</b><span>gestopt</span></a>" +
        "<a class=`"tile$(if ($problems.Count) { ' bad' })`" href=`"#aandacht`"><b>$($problems.Count)</b><span>$(if ($problems.Count -eq 1) { 'probleem' } else { 'problemen' })</span></a></div>"

    $attention = ''
    if ($problems.Count) {
        $items = foreach ($s in $problems) {
            $n = [uri]::EscapeDataString($s.Name)
            $why = if ($s.Error) { " <span class=`"hint`">$(E $s.Error)</span>" } else { '' }
            "<li><a href=`"/servers/$n`"><b>$(E $s.Name)</b></a> $(Get-GsmBadgeHtml $s.Status)$why</li>"
        }
        $attention = "<div id=`"aandacht`" class=`"flash error`"><b>Aandacht nodig</b><ul>$($items -join '')</ul></div>"
    }

    $cards = foreach ($s in $Servers) {
        $n = [uri]::EscapeDataString($s.Name)
        $game = if ($GameNames.ContainsKey($s.Game)) { $GameNames[$s.Game] } else { $s.Game }
        $players = if ($s.Players) { "<span class=`"hint`">$(E $s.Players) spelers</span>" } else { '' }
        if ((Get-GsmWebProperty $s 'UpdateAvailable')) { $players += "<a class=`"hint warn`" href=`"/servers/$n#versie`">Nieuwe versie beschikbaar</a>" }
        "<div class=`"card`"><div class=`"card-head`"><a href=`"/servers/$n`"><b>$(E $s.Name)</b></a> $(Get-GsmBadgeHtml $s.Status)</div>" +
        "<div class=`"hint`">$(E $game) &middot; $(E $s.Host)</div>$players" +
        "$(Get-GsmServerActionHtml -Name $s.Name -Status $s.Status)<a class=`"more`" href=`"/servers/$n#join`">Hoe verbinden?</a></div>"
    }
    if (-not $cards) {
        $cards = '<p class="muted">Je hebt nog geen servers. Klik op <b>+ Nieuwe server</b> om je eerste server te maken.</p>'
    }

    $eventRows = foreach ($e in $Events) {
        "<tr class=`"$(Get-GsmLevelClass $e.level)`"><td class=`"time`" data-label=`"Tijd`">$(E ([datetime]$e.timestamp).ToString('dd/MM HH:mm'))</td><td data-label=`"Server`">$(E $e.server)</td><td data-label=`"Bericht`">$(E $e.message)</td></tr>"
    }
    $eventsHtml = if ($eventRows) { "<table class=`"cards`"><tbody>$($eventRows -join '')</tbody></table>" }
                  else { '<p class="hint">Geen waarschuwingen of fouten in de laatste 24 uur.</p>' }

    @"
<div class="toolbar"><p class="lead">Je gameservers in &eacute;&eacute;n oogopslag.</p><a class="button primary" href="/servers/new">+ Nieuwe server</a></div>
<section id="overzicht" data-live>$tiles$attention<div class="cardgrid">$($cards -join '')</div>
<p class="hint">Wordt elke 15 seconden vanzelf bijgewerkt.</p></section>
<section id="meldingen"><h2>Laatste waarschuwingen</h2>$eventsHtml<p><a href="/logs">Alle logs</a></p></section>
<section id="snel"><h2>Snel naar</h2><ul class="quick">
<li><a href="/help/gsm">Op je gsm gebruiken</a> <span class="hint">adres en stappen</span></li>
<li><a href="/notifications">Meldingen in Discord</a> <span class="hint">bericht bij een crash of mislukte back-up</span></li>
<li><a href="/hosts">Hosts</a> <span class="hint">computers waarop servers draaien</span></li>
<li><a href="/reports">Rapporten</a> <span class="hint">uptime, crashes en back-ups per dag</span></li>
</ul></section>
"@
}

function Get-GsmLanAddress {
    <#
    .SYNOPSIS
        This computer's IPv4 addresses in a home network (10.x, 172.16-31.x, 192.168.x), without
        Docker's and other virtual adapters: the addresses a phone on the same Wi-Fi can use.
    #>
    $virtual = '^(docker|br-|veth|virbr|vmnet|vboxnet|tailscale|zt|wg|lo)'
    foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up' -or $nic.Name -match $virtual -or $nic.Description -match 'Hyper-V|VirtualBox|VMware|WSL') { continue }
        foreach ($a in $nic.GetIPProperties().UnicastAddresses) {
            $ip = $a.Address
            if ($ip.AddressFamily -ne 'InterNetwork') { continue }
            $b = $ip.GetAddressBytes()
            if ($b[0] -eq 10 -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168)) { $ip.ToString() }
        }
    }
}

function Get-GsmPhoneAccessHtml {
    <#
    .SYNOPSIS
        The live part of the phone guide: the address to type on the phone, or a warning when the
        web interface only listens on this computer.
    #>
    param([string]$ListenAddress = 'localhost', [int]$Port = 8765, [string[]]$LanAddresses = @())
    if ($ListenAddress -in 'localhost', '127.0.0.1', '::1', '[::1]') {
        return "<div class=`"flash warn`"><b>Nu nog niet bereikbaar vanaf je gsm.</b> De webinterface luistert alleen op deze computer ($(E $ListenAddress)). " +
            "Stop hem en start hem opnieuw met <code>./web/Start-GsmWeb.ps1 -Address 0.0.0.0</code> (stap 1 hieronder).</div>"
    }
    if (-not $LanAddresses) {
        return "<div class=`"flash warn`">Geen adres in een thuisnetwerk gevonden. Zoek het IP-adres van deze computer op (stap 3 hieronder) en typ <code>http://&lt;adres&gt;:$Port</code> op je gsm.</div>"
    }
    $urls = ($LanAddresses | ForEach-Object { "<code class=`"big`">http://$(E $_):$Port</code>" }) -join ' of '
    "<div class=`"flash info`"><b>Typ dit op je gsm:</b> $urls<div class=`"hint`">Je gsm moet op dezelfde wifi zitten als deze computer.</div></div>"
}

function ConvertTo-GsmGuideHtml {
    <#
    .SYNOPSIS
        A guide from docs/ (Markdown) as HTML for a help page: {placeholders} filled in with
        -Values (the server's own port, address, ...), links to other sites open in a new tab,
        table cells get their column name (shown on phones), and the title (first heading) is returned apart.
    .EXAMPLE
        ConvertTo-GsmGuideHtml -Path docs/minecraft-internet.md -Values @{ poort = '25565' }
    #>
    param([Parameter(Mandatory)][string]$Path, [hashtable]$Values = @{})
    $md = Get-Content -Path $Path -Raw -Encoding utf8
    foreach ($k in $Values.Keys) { $md = $md.Replace("{$k}", "$($Values[$k])") }
    $html = (ConvertFrom-Markdown -InputObject $md).Html -replace '<a href="(https?://[^"]+)"', '<a href="$1" target="_blank" rel="noopener"'
    # On a phone the table rows are stacked: each cell gets its column name (shown before it via CSS).
    $html = [regex]::Replace($html, '(?s)<table>.*?</table>', {
        param($m)
        $heads = @([regex]::Matches($m.Value, '(?s)<th[^>]*>(.*?)</th>') | ForEach-Object { ($_.Groups[1].Value -replace '<[^>]+>', '').Trim() })
        $n = @{ i = 0 }
        [regex]::Replace($m.Value, '<td([^>]*)>', {
            param($c)
            $h = if ($heads.Count) { $heads[$n.i % $heads.Count] } else { '' }
            $n.i++
            if ($h) { '<td' + $c.Groups[1].Value + ' data-label="' + $h + '">' } else { $c.Value }
        }.GetNewClosure())
    })
    $title = if ($html -match '<h1[^>]*>(.*?)</h1>') { [System.Net.WebUtility]::HtmlDecode($Matches[1]) } else { 'Uitleg' }
    [pscustomobject]@{ Title = $title; Html = ($html -replace '(?s)<h1[^>]*>.*?</h1>', '') }
}

function Get-GsmGuideValue {
    <#
    .SYNOPSIS
        The values a guide fills in: server name and page, this computer's address, the game's
        ports and protocol. Without a server: the game's default ports and an example address.
    .PARAMETER Ports
        The server's ports as Get-GameServer shows them ("udp/27015, udp/27016"); else the profile's.
    .EXAMPLE
        Get-GsmGuideValue -GameProfile (Get-GameProfile -Id unturned) -Name vrienden -Ports 'udp/27015, udp/27016' -Address 192.168.0.10
    #>
    param([Parameter(Mandatory)]$GameProfile, [string]$Name, [string]$Ports, [string]$Address)
    $list = @()
    if ($Ports) {
        foreach ($p in ($Ports -split ',\s*')) { if ($p -match '^(tcp|udp)/(\d+)$') { $list += [pscustomobject]@{ Protocol = $Matches[1]; Port = [int]$Matches[2] } } }
    }
    if (-not $list) {
        $first = $null
        foreach ($p in @($GameProfile.Ports)) {
            $port = Get-GsmWebProperty $p 'DefaultHostPort'
            if (-not $port -and $first) { $port = $first + [int](Get-GsmWebProperty $p 'Offset') }
            if (-not $first) { $first = $port }
            $list += [pscustomobject]@{ Protocol = $p.Protocol; Port = [int]$port }
        }
    }
    $ip = if ($Address) { $Address } else { '192.168.1.50' }
    $poort = $list[0].Port
    $poort2 = if ($list.Count -gt 1) { $list[1].Port } else { $poort }
    @{
        server      = $(if ($Name) { $Name } else { 'jouw server' })
        serverpagina = $(if ($Name) { "/servers/$([uri]::EscapeDataString($Name))" } else { '/' })
        ip          = $ip
        adres       = "$($ip):$poort"
        poort       = "$poort"
        poort2      = "$poort2"
        poortbereik = $(if ($poort2 -eq $poort + 1) { "$poort-$poort2" } else { "$poort" })
        protocol    = "$($list[0].Protocol)".ToUpper()
    }
}

function Get-GsmNiceMax {
    # Top of a chart's value axis: a round number at or above the highest value (1, 2, 2.5, 5 x 10^n).
    param([double]$Value, [double]$Minimum = 1)
    $v = [math]::Max($Value, $Minimum)
    $exp = [math]::Pow(10, [math]::Floor([math]::Log10($v)))
    foreach ($m in 1, 2, 2.5, 5, 10) { if ($m * $exp -ge $v) { return $m * $exp } }
}

function Select-GsmChartPoint {
    <#
    .SYNOPSIS
        Keeps at most Max points by averaging neighbours (a day of samples every minute is
        1440 points; a 600-pixel chart cannot show more than a few hundred).
    #>
    param([object[]]$Points = @(), [int]$Max = 300)
    if ($Points.Count -le $Max) { return $Points }
    $size = [math]::Ceiling($Points.Count / $Max)
    for ($i = 0; $i -lt $Points.Count; $i += $size) {
        $chunk = $Points[$i..([math]::Min($i + $size, $Points.Count) - 1)]
        [pscustomobject]@{ Time = $chunk[[int][math]::Floor($chunk.Count / 2)].Time; Value = ($chunk | Measure-Object Value -Average).Average }
    }
}

function Get-GsmChartHtml {
    <#
    .SYNOPSIS
        A small line chart (inline SVG) of one measure over time, with a hover/keyboard readout.
    .DESCRIPTION
        One series per chart, so no legend: the title names it. A gap of more than 3 times the
        usual interval (server stopped) breaks the line instead of drawing a straight bridge.
    #>
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Unit,
        [object[]]$Points = @(),
        [Parameter(Mandatory)][datetime]$From,
        [Parameter(Mandatory)][datetime]$To,
        [double]$MinimumMax = 1
    )
    if (-not $Points.Count) {
        return "<figure class=`"chart`"><figcaption>$(E $Title)</figcaption><p class=`"muted`">Nog geen metingen in deze periode. De server wordt gemeten zolang hij draait.</p></figure>"
    }
    $w = 600; $h = 170; $l = 48; $r = 12; $t = 10; $b = 24
    $pw = $w - $l - $r; $ph = $h - $t - $b
    $max = Get-GsmNiceMax -Value (($Points | Measure-Object Value -Maximum).Maximum) -Minimum $MinimumMax
    $span = [math]::Max(1, ($To - $From).TotalSeconds)
    $inv = [cultureinfo]::InvariantCulture
    $xy = foreach ($p in $Points) {
        [pscustomobject]@{ X = $l + $pw * (($p.Time - $From).TotalSeconds / $span); Y = $t + $ph * (1 - $p.Value / $max); Time = $p.Time; Value = $p.Value }
    }
    $gaps = @(for ($i = 1; $i -lt $xy.Count; $i++) { ($xy[$i].Time - $xy[$i - 1].Time).TotalSeconds }) | Sort-Object
    $usual = if ($gaps.Count) { $gaps[[int][math]::Floor($gaps.Count / 2)] } else { 60 }
    $d = for ($i = 0; $i -lt $xy.Count; $i++) {
        $cmd = if ($i -eq 0 -or ($xy[$i].Time - $xy[$i - 1].Time).TotalSeconds -gt 3 * [math]::Max($usual, 30)) { 'M' } else { 'L' }
        $cmd + $xy[$i].X.ToString('0.#', $inv) + ',' + $xy[$i].Y.ToString('0.#', $inv)
    }
    $grid = foreach ($f in 0, 0.5, 1) {
        $y = ($t + $ph * (1 - $f)).ToString('0.#', $inv)
        $label = ($max * $f).ToString('0.##', $inv)
        "<line x1=`"$l`" x2=`"$($w - $r)`" y1=`"$y`" y2=`"$y`" class=`"grid`"/><text x=`"$($l - 6)`" y=`"$y`" class=`"ylab`">$label</text>"
    }
    $fmt = if ($span -gt 36 * 3600) { 'dd/MM HH:mm' } else { 'HH:mm' }
    $xlabels = foreach ($f in 0, 0.5, 1) {
        $anchor = switch ($f) { 0 { 'start' } 1 { 'end' } default { 'middle' } }
        "<text x=`"$(($l + $pw * $f).ToString('0.#', $inv))`" y=`"$($h - 6)`" class=`"xlab`" text-anchor=`"$anchor`">$(E $From.AddSeconds($span * $f).ToString($fmt))</text>"
    }
    $last = $Points[-1]
    $data = ($xy | ForEach-Object { '[' + $_.X.ToString('0.#', $inv) + ',' + $_.Y.ToString('0.#', $inv) + ',"' + $_.Time.ToString('dd/MM HH:mm') + '",' + ([math]::Round($_.Value, 1)).ToString($inv) + ']' }) -join ','
    @"
<figure class="chart" id="$(E $Id)"><figcaption>$(E $Title) <span class="hint">nu $(E ([math]::Round($last.Value, 1).ToString($inv))) $(E $Unit)</span></figcaption>
<div class="chart-box"><svg viewBox="0 0 $w $h" role="img" aria-label="$(E $Title), laatste waarde $(E ([math]::Round($last.Value, 1))) $(E $Unit)" tabindex="0" data-points="$(E "[$data]")" data-unit="$(E $Unit)">
$($grid -join '')$($xlabels -join '')<path d="$($d -join ' ')" class="line"/><line class="cross" y1="$t" y2="$($t + $ph)" visibility="hidden"/><circle class="dot" r="4" visibility="hidden"/>
<rect x="$l" y="0" width="$pw" height="$h" fill="transparent" class="hit"/></svg><div class="tip" hidden></div></div></figure>
"@
}

function Get-GsmUsageHtml {
    <#
    .SYNOPSIS
        The "Gebruik" section of a server page: CPU and memory charts, a period choice, the
        numbers as a table, and (with -MaxMemoryGB) a form for the most memory the server may use.
    .PARAMETER RestartNeeded
        The new limit only works after a restart (Java game that is running): the button says so.
    #>
    param([Parameter(Mandatory)][string]$Name, [object[]]$Samples = @(), [int]$Hours = 24, [datetime]$Now = (Get-Date),
        [int]$MaxMemoryGB, [int]$MinMemoryGB = 1, [bool]$RestartNeeded)
    $n = [uri]::EscapeDataString($Name)
    $from = $Now.AddHours(-$Hours)
    $cpu = @(Select-GsmChartPoint -Points @($Samples | ForEach-Object { [pscustomobject]@{ Time = $_.Time; Value = $_.CpuPercent } }))
    $mem = @(Select-GsmChartPoint -Points @($Samples | ForEach-Object { [pscustomobject]@{ Time = $_.Time; Value = $_.MemoryMB } }))
    $periods = (1, 6, 24, 168 | ForEach-Object {
        $label = switch ($_) { 1 { '1 uur' } 6 { '6 uur' } 24 { '24 uur' } 168 { '7 dagen' } }
        $cls = if ($_ -eq $Hours) { ' class="active"' } else { '' }
        "<a href=`"/servers/$n`?hours=$_#gebruik`"$cls>$label</a>"
    }) -join ''
    $limit = @($Samples | Where-Object MemoryLimitMB | Select-Object -Last 1)
    $limitText = if ($MaxMemoryGB) { '' } elseif ($limit) { " Er is $([math]::Round($limit[0].MemoryLimitMB / 1024, 1)) GB geheugen beschikbaar." } else { '' }
    $memoryForm = ''
    if ($MaxMemoryGB) {
        $last = @($Samples | Where-Object MemoryMB | Select-Object -Last 1)
        $inUse = if ($last) { "Nu in gebruik: <b>$(E ([math]::Round($last[0].MemoryMB / 1024, 1))) GB</b> van maximaal $(E $MaxMemoryGB) GB. " } else { '' }
        $button = if ($RestartNeeded) {
            "<button class=`"primary`" data-busy=`"Opslaan en herstarten...`">Opslaan en herstarten</button>"
        } else { "<button class=`"primary`" data-busy=`"Opslaan...`">Opslaan</button>" }
        $confirm = if ($RestartNeeded) { " onsubmit=`"return confirm('De server wordt even gestopt en opnieuw gestart om het nieuwe maximum te gebruiken. Doorgaan?')`"" } else { '' }
        $memoryForm = @"
<form method="post" action="/servers/$n/memory" class="memory-form"$confirm>$(Get-GsmCsrfFieldHtml)
<label for="maxMemory">Maximaal geheugen (GB)</label>
<div class="memory-row"><input id="maxMemory" name="maxMemory" type="number" min="$MinMemoryGB" max="256" step="1" value="$MaxMemoryGB" required>$button</div>
<div class="hint">${inUse}De server start klein en groeit tot dit maximum als het nodig is; als het rustig is, geeft hij geheugen terug. Heeft hij meer nodig, dan krijg je lag: zet het maximum dan hoger. Minimum: $MinMemoryGB GB.</div>
</form>
"@
    }
    $rows = foreach ($p in @(Select-GsmChartPoint -Points @($Samples | ForEach-Object { [pscustomobject]@{ Time = $_.Time; Value = $_.CpuPercent; Mem = $_.MemoryMB } }) -Max 48)) {
        $m = @($Samples | Where-Object { $_.Time -eq $p.Time } | Select-Object -First 1)
        $memText = if ($m) { [math]::Round($m[0].MemoryMB) } else { '' }
        "<tr><td>$(E $p.Time.ToString('dd/MM HH:mm'))</td><td>$(E ([math]::Round($p.Value, 1)))</td><td>$(E $memText)</td></tr>"
    }
    $table = if ($rows) { "<details><summary class=`"hint`">Als tabel</summary><table><thead><tr><th>Tijd</th><th>CPU (%)</th><th>Geheugen (MB)</th></tr></thead><tbody>$($rows -join '')</tbody></table></details>" } else { '' }
    @"
<section id="gebruik"><h2>Gebruik</h2>
<p class="hint">Hoeveel rekenkracht en geheugen de server gebruikt, elke monitorronde gemeten. 100 % CPU is &eacute;&eacute;n volledige processorkern.$limitText</p>
$memoryForm
<nav class="periods">$periods</nav>
<div class="charts">$(Get-GsmChartHtml -Id 'chart-cpu' -Title 'CPU' -Unit '%' -Points $cpu -From $from -To $Now -MinimumMax 10)$(Get-GsmChartHtml -Id 'chart-mem' -Title 'Geheugen' -Unit 'MB' -Points $mem -From $from -To $Now -MinimumMax 100)</div>
$table
<script>
// Hover or arrow keys: a hairline snaps to the nearest measurement and shows its time and value.
document.querySelectorAll('#gebruik svg[data-points]').forEach(svg => {
  const pts = JSON.parse(svg.dataset.points), unit = svg.dataset.unit;
  const cross = svg.querySelector('.cross'), dot = svg.querySelector('.dot'), tip = svg.parentElement.querySelector('.tip');
  let idx = pts.length - 1;
  function show(i) {
    idx = Math.max(0, Math.min(pts.length - 1, i));
    const [x, y, time, value] = pts[idx];
    cross.setAttribute('x1', x); cross.setAttribute('x2', x); cross.setAttribute('visibility', 'visible');
    dot.setAttribute('cx', x); dot.setAttribute('cy', y); dot.setAttribute('visibility', 'visible');
    tip.replaceChildren();
    const v = document.createElement('b'); v.textContent = value + ' ' + unit;
    const t = document.createElement('span'); t.textContent = ' ' + time;
    tip.append(v, t); tip.hidden = false;
    tip.style.left = (x / svg.viewBox.baseVal.width * 100) + '%';
  }
  function hide() { cross.setAttribute('visibility', 'hidden'); dot.setAttribute('visibility', 'hidden'); tip.hidden = true; }
  svg.addEventListener('pointermove', e => {
    const p = svg.createSVGPoint(); p.x = e.clientX; p.y = e.clientY;
    const x = p.matrixTransform(svg.getScreenCTM().inverse()).x;
    let best = 0; pts.forEach((q, i) => { if (Math.abs(q[0] - x) < Math.abs(pts[best][0] - x)) best = i; });
    show(best);
  });
  svg.addEventListener('pointerleave', hide); svg.addEventListener('blur', hide);
  svg.addEventListener('focus', () => show(idx));
  svg.addEventListener('keydown', e => {
    if (e.key === 'ArrowLeft') { show(idx - 1); e.preventDefault(); }
    if (e.key === 'ArrowRight') { show(idx + 1); e.preventDefault(); }
  });
});
</script></section>
"@
}

Export-ModuleMember -Function *
