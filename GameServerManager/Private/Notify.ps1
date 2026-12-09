# Notifications to Discord (webhook) for things that happen while nobody is watching:
# crashes, restarts, a server that hangs, failed backups. Triggered by Write-GsmLog, so every
# event that is logged can also be sent, without extra calls in the rest of the module.

# Which log entries become a message: "<action>/<result>" -> title and colour (Discord: RGB as int).
$script:NotificationEvents = [ordered]@{
    'Monitor/Restarting'   = @{ Title = 'Server gecrasht of vastgelopen, wordt herstart'; Color = 0xF59E0B }
    'Monitor/GaveUp'       = @{ Title = 'Server gecrasht, herstarten opgegeven'; Color = 0xDC2626 }
    'Monitor/Recovered'    = @{ Title = 'Server weer online'; Color = 0x16A34A }
    'Monitor/Unresponsive' = @{ Title = 'Server reageert niet'; Color = 0xF59E0B }
    'Monitor/Missing'      = @{ Title = 'Container ontbreekt'; Color = 0xDC2626 }
    'Monitor/Unknown'      = @{ Title = 'Host niet bereikbaar'; Color = 0xF59E0B }
    'Backup/Failed'        = @{ Title = 'Back-up mislukt'; Color = 0xDC2626 }
    'Move/Success'         = @{ Title = 'Server verplaatst'; Color = 0x16A34A }
    'Move/Failed'          = @{ Title = 'Verplaatsen mislukt (server staat nog op de oude host)'; Color = 0xDC2626 }
    'CopyBackup/Failed'    = @{ Title = 'Back-up kopiëren naar andere host mislukt'; Color = 0xDC2626 }
    'Autosave/Failed'      = @{ Title = 'Automatisch opslaan mislukt'; Color = 0xDC2626 }
    'Update/Success'       = @{ Title = 'Server bijgewerkt'; Color = 0x16A34A }
    'Update/Available'     = @{ Title = 'Nieuwe versie beschikbaar'; Color = 0x2563EB }
    'Update/Failed'        = @{ Title = 'Update mislukt'; Color = 0xDC2626 }
    'Update/RolledBack'    = @{ Title = 'Update mislukt, teruggezet'; Color = 0xDC2626 }
    'Output/Warning'       = @{ Title = 'Waarschuwing van de server'; Color = 0xF59E0B }
    'Output/Error'         = @{ Title = 'Fout gemeld door de server'; Color = 0xDC2626 }
}

$script:DiscordWebhookPattern = '^https://(?:(?:ptb|canary)\.)?(?:discord|discordapp)\.com/api/webhooks/\d{5,30}/[A-Za-z0-9_-]{20,120}$'

function Get-GsmNotificationEvent {
    <#
    .SYNOPSIS
        The notification for a log entry ($null when it is not one of the enabled events).
    #>
    param([Parameter(Mandatory)]$Entry, [string[]]$Enabled = @($script:NotificationEvents.Keys))
    $key = "$($Entry.action)/$($Entry.result)"
    if (-not $script:NotificationEvents.Contains($key) -or $key -notin $Enabled) { return $null }
    $script:NotificationEvents[$key] + @{ Key = $key }
}

function New-GsmDiscordPayload {
    <#
    .SYNOPSIS
        The JSON body for a Discord webhook: one embed with title, message, server and host.
    #>
    # Only builds a string; nothing is changed or sent here.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Title, [Parameter(Mandatory)][string]$Message, [int]$Color = 0x2563EB,
        [string]$Server, [string]$HostName, [datetime]$Time = (Get-Date))
    $fields = @()
    if ($Server) { $fields += @{ name = 'Server'; value = $Server; inline = $true } }
    if ($HostName) { $fields += @{ name = 'Host'; value = $HostName; inline = $true } }
    # Discord limits: title 256, description 4096 characters. No @everyone pings from log text.
    $cut = { param($t, $n) if ($t.Length -gt $n) { $t.Substring(0, $n - 1) + [char]0x2026 } else { $t } }
    @{
        username         = 'Game Server Manager'
        allowed_mentions = @{ parse = @() }
        embeds           = @(@{
            title       = & $cut $Title 256
            description = & $cut $Message 4000
            color       = $Color
            fields      = $fields
            timestamp   = $Time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        })
    } | ConvertTo-Json -Depth 6 -Compress
}

function Send-GsmDiscordMessage {
    <#
    .SYNOPSIS
        Posts a payload to a webhook URL. Throws with a readable reason when it fails.
    #>
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Payload, [int]$TimeoutSeconds = 5)
    try {
        Invoke-RestMethod -Uri $Url -Method Post -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($Payload)) -TimeoutSec $TimeoutSeconds | Out-Null
    }
    catch {
        $code = if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { $null }
        $reason = switch ($code) {
            401 { 'de webhook-URL is ongeldig (401)' }
            404 { 'de webhook bestaat niet meer (404): maak in Discord een nieuwe' }
            429 { 'Discord vraagt even te wachten (429, te veel berichten)' }
            $null { $_.Exception.Message }
            default { "Discord antwoordde met $code" }
        }
        throw "Discord-melding niet verstuurd: $reason"
    }
}

function Invoke-GsmNotification {
    <#
    .SYNOPSIS
        Called by Write-GsmLog for every entry: sends it to Discord when it is an enabled event
        and a webhook is set. Never throws (a failed message must not break the action itself);
        a failure is logged as Notify/Failed, which is not an event, so it cannot loop.
    #>
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)]$Settings)
    $cfg = $Settings.Notifications
    if (-not $cfg -or -not $cfg.DiscordWebhookUrl) { return }
    $notice = Get-GsmNotificationEvent -Entry $Entry -Enabled @($cfg.Events)
    if (-not $notice) { return }
    try {
        $payload = New-GsmDiscordPayload -Title $notice.Title -Message $Entry.message -Color $notice.Color -Server $Entry.server -HostName $Entry.host -Time ([datetime]$Entry.timestamp)
        Send-GsmDiscordMessage -Url $cfg.DiscordWebhookUrl -Payload $payload
    }
    catch {
        Write-GsmLog -Level WARNING -Message $_.Exception.Message -HostName $Entry.host -Server $Entry.server -Action 'Notify' -Result 'Failed'
    }
}

function Save-GsmSetting {
    # Writes settings.json (atomic replace). Used by the cmdlets that change a setting.
    param([Parameter(Mandatory)][hashtable]$Settings)
    $file = Get-GsmPath -Name Settings
    $Settings | ConvertTo-Json -Depth 6 | Set-Content -Path "$file.tmp" -Encoding utf8
    Move-Item -Path "$file.tmp" -Destination $file -Force
}
