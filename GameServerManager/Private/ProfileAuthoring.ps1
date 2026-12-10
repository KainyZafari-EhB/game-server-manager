# Pure helpers for making game profiles from user input (New-GameProfile, the web "Games" page).

function ConvertFrom-GsmPortSpec {
    <#
    .SYNOPSIS
        Parses "name port/protocol" strings (e.g. "game 27015/udp") into profile port entries.
        The port number is used both inside the container and as the default host port.
    #>
    param([string[]]$Spec = @())
    $problems = [System.Collections.Generic.List[string]]::new()
    $ports = foreach ($line in $Spec) {
        $text = "$line".Trim()
        if (-not $text) { continue }
        if ($text -cnotmatch '^(?<name>[a-z0-9][a-z0-9-]{0,19})\s+(?<port>\d{1,5})/(?<proto>tcp|udp)$') {
            $problems.Add("'$text' (verwacht bv. 'game 27015/udp')")
            continue
        }
        $number = [int]$Matches.port
        if ($number -lt 1 -or $number -gt 65535) { $problems.Add("'$text': poort moet tussen 1 en 65535 liggen"); continue }
        [ordered]@{ Name = $Matches.name; ContainerPort = $number; Protocol = $Matches.proto; DefaultHostPort = $number }
    }
    if ($problems.Count) { throw "Ongeldige poort: $($problems -join '; ')" }
    @($ports)
}

function ConvertFrom-GsmEnvironmentSpec {
    <#
    .SYNOPSIS
        Parses "KEY=value" strings into a hashtable (empty lines are ignored; the value may be empty).
    #>
    param([string[]]$Spec = @())
    $environment = [ordered]@{}
    foreach ($line in $Spec) {
        $text = "$line".Trim()
        if (-not $text) { continue }
        if ($text -notmatch '^(?<key>[A-Za-z_][A-Za-z0-9_]*)=(?<value>.*)$') {
            throw "Ongeldige omgevingsvariabele '$text' (verwacht NAAM=waarde, bv. EULA=TRUE)"
        }
        $environment[$Matches.key] = $Matches.value
    }
    $environment
}

function ConvertTo-GsmPsd1 {
    <#
    .SYNOPSIS
        Writes a value (hashtable, array, string, number, bool, $null) as PowerShell data-file text.
        Strings are single-quoted with quotes doubled, so no user text can become code; the result
        is read back with Import-PowerShellDataFile, which only accepts data anyway.
    #>
    param($Value, [int]$Indent = 0)
    $pad = ' ' * $Indent
    if ($null -eq $Value) { return '$null' }
    if ($Value -is [bool]) { return $(if ($Value) { '$true' } else { '$false' }) }
    if ($Value -is [int] -or $Value -is [long]) { return "$Value" }
    if ($Value -is [double] -or $Value -is [decimal]) { return $Value.ToString([cultureinfo]::InvariantCulture) }
    if ($Value -is [string]) { return "'" + ($Value -replace "'", "''") + "'" }
    if ($Value -is [System.Collections.IDictionary]) {
        if (-not $Value.Count) { return '@{}' }
        $lines = foreach ($k in $Value.Keys) {
            if ("$k" -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { throw "Ongeldige sleutel '$k'" }
            "$pad    $k = $(ConvertTo-GsmPsd1 -Value $Value[$k] -Indent ($Indent + 4))"
        }
        return "@{`n$($lines -join "`n")`n$pad}"
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @($Value | ForEach-Object { ConvertTo-GsmPsd1 -Value $_ -Indent ($Indent + 4) })
        if (-not $items.Count) { return '@()' }
        return "@(`n$(($items | ForEach-Object { "$pad    $_" }) -join "`n")`n$pad)"
    }
    throw "Waarde van type $($Value.GetType().Name) kan niet in een profiel."
}
