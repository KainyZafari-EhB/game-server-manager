function Set-GsmNotification {
    <#
    .SYNOPSIS
        Sets the Discord webhook that gets a message for crashes, restarts, a server that hangs
        and failed backups. -Disable removes it again.
    .DESCRIPTION
        Make the webhook in Discord: Server settings > Integrations > Webhooks > New webhook >
        Copy webhook URL. The URL works like a password (anyone with it can post in the channel):
        it is kept in settings.json in the configuration folder, never in the repository.
        -Events chooses which events are sent (Get-GsmNotification shows them all).
    .EXAMPLE
        Set-GsmNotification -DiscordWebhookUrl 'https://discord.com/api/webhooks/123.../abc...'
        Send-GsmTestNotification
    .EXAMPLE
        Set-GsmNotification -Events 'Monitor/GaveUp', 'Backup/Failed'
    .EXAMPLE
        Set-GsmNotification -Disable
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Set')]
    param(
        [Parameter(ParameterSetName = 'Set')][string]$DiscordWebhookUrl,
        [Parameter(ParameterSetName = 'Set')][string[]]$Events,
        [Parameter(Mandatory, ParameterSetName = 'Disable')][switch]$Disable
    )
    $settings = Get-GsmSetting
    if ($Disable) {
        if (-not $PSCmdlet.ShouldProcess('Discord', 'Meldingen uitzetten')) { return }
        $settings.Notifications.DiscordWebhookUrl = ''
        Save-GsmSetting -Settings $settings
        Write-GsmLog -Message 'Discord-meldingen uitgezet' -Action 'SetNotification' -Result 'Success'
        return Get-GsmNotification
    }
    if ($PSBoundParameters.ContainsKey('DiscordWebhookUrl')) {
        $url = $DiscordWebhookUrl.Trim()
        if ($url -notmatch $script:DiscordWebhookPattern) {
            throw 'Ongeldige Discord-webhook: verwacht https://discord.com/api/webhooks/<nummer>/<token> (Discord: Kanaal bewerken > Integraties > Webhooks > Webhook-URL kopiëren).'
        }
        $settings.Notifications.DiscordWebhookUrl = $url
    }
    if ($PSBoundParameters.ContainsKey('Events')) {
        $unknown = @($Events | Where-Object { $_ -notin $script:NotificationEvents.Keys })
        if ($unknown) { throw "Onbekende gebeurtenis(sen): $($unknown -join ', '). Geldig: $($script:NotificationEvents.Keys -join ', ')" }
        $settings.Notifications.Events = @($Events)
    }
    if (-not $PSCmdlet.ShouldProcess('Discord', 'Meldingen instellen')) { return }
    Save-GsmSetting -Settings $settings
    Write-GsmLog -Message "Discord-meldingen ingesteld ($(@($settings.Notifications.Events).Count) soorten gebeurtenissen)" -Action 'SetNotification' -Result 'Success'
    Get-GsmNotification
}

function Get-GsmNotification {
    <#
    .SYNOPSIS
        Shows whether Discord messages are on, for which events, and the webhook (token hidden).
    .EXAMPLE
        Get-GsmNotification | Select-Object -ExpandProperty Events
    #>
    [CmdletBinding()]
    param()
    $cfg = (Get-GsmSetting).Notifications
    $url = "$($cfg.DiscordWebhookUrl)"
    $enabled = @($cfg.Events)
    [pscustomobject]@{
        PSTypeName = 'Gsm.Notification'
        Enabled    = [bool]$url
        # The token at the end is a secret: show only its first characters.
        Webhook    = if ($url -match '^(.*/webhooks/\d+/)(.{4})') { "$($Matches[1])$($Matches[2])..." } else { $null }
        Events     = @(foreach ($k in $script:NotificationEvents.Keys) {
            [pscustomobject]@{ Event = $k; Title = $script:NotificationEvents[$k].Title; Enabled = $k -in $enabled }
        })
    }
}

function Send-GsmTestNotification {
    <#
    .SYNOPSIS
        Sends a test message to the Discord webhook, to check that it arrives.
    .EXAMPLE
        Send-GsmTestNotification
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()
    $url = (Get-GsmSetting).Notifications.DiscordWebhookUrl
    if (-not $url) { throw 'Er is nog geen Discord-webhook ingesteld: Set-GsmNotification -DiscordWebhookUrl <url>.' }
    if (-not $PSCmdlet.ShouldProcess('Discord', 'Testbericht sturen')) { return }
    $payload = New-GsmDiscordPayload -Title 'Testbericht' -Message "Meldingen van de Game Server Manager komen in dit kanaal aan. Verstuurd door $(Get-GsmAuditUser)." -Color 0x2563EB
    try { Send-GsmDiscordMessage -Url $url -Payload $payload }
    catch {
        Write-GsmLog -Level WARNING -Message $_.Exception.Message -Action 'Notify' -Result 'Failed'
        throw
    }
    Write-GsmLog -Message 'Testbericht naar Discord gestuurd' -Action 'Notify' -Result 'Success'
}
