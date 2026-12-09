# Warnings the game server itself prints ("Can't keep up!"), turned into log entries.
# Pure helpers: the monitor reads the new output lines and calls these.

function Find-GsmOutputAlert {
    <#
    .SYNOPSIS
        Groups output lines that match one of the profile's OutputAlerts rules.
    .DESCRIPTION
        Each line counts for the first rule it matches (the order in the profile matters: a
        specific rule before a general one), unless it also matches that rule's Ignore pattern.
        Returns one object per rule that matched: Id, Level, Message, Count, Text (the first line).
    .EXAMPLE
        Find-GsmOutputAlert -Lines $lines -Rules (Get-GameProfile -Id minecraft-java).OutputAlerts
    #>
    param([object[]]$Lines = @(), [object[]]$Rules = @())
    $found = [ordered]@{}
    foreach ($line in $Lines) {
        $text = "$($line.Text)"
        foreach ($rule in $Rules) {
            if ($text -notmatch $rule.Pattern) { continue }
            $ignore = Get-GsmOptional $rule 'Ignore'
            if ($ignore -and $text -match $ignore) { break }
            if (-not $found.Contains($rule.Id)) {
                $found[$rule.Id] = [pscustomobject]@{ Id = $rule.Id; Level = $rule.Level; Message = $rule.Message; Count = 0; Text = $text }
            }
            $found[$rule.Id].Count++
            break
        }
    }
    @($found.Values)
}

function Select-GsmOutputAlertToLog {
    <#
    .SYNOPSIS
        Which alerts to log now: the same kind at most once per RepeatMinutes per server.
    .DESCRIPTION
        State is the server's record field OutputAlerts (Id -> LastLogged, Suppressed): it is
        updated in place. An alert that is held back is counted, and that count is added to the
        next entry of that kind ("N keer sinds de vorige melding").
    .EXAMPLE
        Select-GsmOutputAlertToLog -Alerts $alerts -State $rec.OutputAlerts -RepeatMinutes 15
    #>
    param([object[]]$Alerts = @(), [Parameter(Mandatory)][hashtable]$State, [int]$RepeatMinutes = 15, [datetime]$Now = (Get-Date))
    foreach ($a in $Alerts) {
        $s = if ($State.ContainsKey($a.Id)) { $State[$a.Id] } else { @{ LastLogged = $null; Suppressed = 0 } }
        $last = if ($s.LastLogged) { [datetime]::Parse("$($s.LastLogged)", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) } else { $null }
        if ($last -and ($Now - $last).TotalMinutes -lt $RepeatMinutes) {
            $State[$a.Id] = @{ LastLogged = $s.LastLogged; Suppressed = [int]$s.Suppressed + $a.Count }
            continue
        }
        $State[$a.Id] = @{ LastLogged = $Now.ToString('o'); Suppressed = 0 }
        [pscustomobject]@{ Id = $a.Id; Level = $a.Level; Message = $a.Message; Text = $a.Text; Count = $a.Count + [int]$s.Suppressed }
    }
}

function Format-GsmOutputAlertMessage {
    <#
    .SYNOPSIS
        The log message for one alert: what it means, the line the server printed, how often.
    .EXAMPLE
        Format-GsmOutputAlertMessage -Server survival -Alert $a
    #>
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)]$Alert)
    $line = "$($Alert.Text)".Trim()
    if ($line.Length -gt 300) { $line = $line.Substring(0, 300) + '...' }
    $times = if ($Alert.Count -gt 1) { " ($($Alert.Count) keer sinds de vorige melding)" } else { '' }
    "Server '$Server': $($Alert.Message)$times. De server schreef: $line"
}
