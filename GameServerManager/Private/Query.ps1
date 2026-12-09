# Steam server query (A2S_INFO): reading the answer and finding the port (pure, no network).
# Format: https://developer.valvesoftware.com/wiki/Server_queries#A2S_INFO

function ConvertFrom-GsmA2SInfo {
    <#
    .SYNOPSIS
        Reads an A2S_INFO answer: server name, map, players, max players, password.
        Throws when the bytes are not an A2S_INFO answer.
    #>
    param([Parameter(Mandatory)][byte[]]$Data)
    if ($Data.Length -lt 6 -or $Data[0] -ne 0xFF -or $Data[1] -ne 0xFF -or $Data[2] -ne 0xFF -or $Data[3] -ne 0xFF) {
        throw 'Geen geldig antwoord op de Steam-query.'
    }
    if ($Data[4] -ne 0x49) { throw ('Onverwacht antwoord op de Steam-query (type 0x{0:X2}).' -f $Data[4]) }
    # Header (4), type (1), protocol (1), then four zero-terminated strings: name, map, folder, game.
    $i = 6
    $strings = foreach ($n in 1..4) {
        $start = $i
        while ($i -lt $Data.Length -and $Data[$i] -ne 0) { $i++ }
        if ($i -ge $Data.Length) { throw 'Onvolledig antwoord op de Steam-query.' }
        [Text.Encoding]::UTF8.GetString($Data, $start, $i - $start)
        $i++
    }
    # Then: app id (2 bytes), players, max players, bots, server type, environment, visibility (1 = password).
    if ($i + 8 -gt $Data.Length) { throw 'Onvolledig antwoord op de Steam-query.' }
    $i += 2
    [pscustomobject]@{
        ServerName       = $strings[0]
        Map              = $strings[1]
        Game             = $strings[3]
        Players          = [int]$Data[$i]
        MaxPlayers       = [int]$Data[$i + 1]
        Bots             = [int]$Data[$i + 2]
        PasswordRequired = [bool]$Data[$i + 5]
    }
}

function Get-GsmQueryPort {
    <#
    .SYNOPSIS
        The host port that answers the Steam query, from the profile's Query.Port (a port name).
        $null when the game has no query.
    #>
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile)
    $query = Get-GsmOptional $GameProfile 'Query'
    if (-not $query) { return $null }
    $port = @($Record.Ports) | Where-Object { $_ -and $_.Name -eq $query.Port } | Select-Object -First 1
    if (-not $port) { return $null }
    [int]$port.HostPort
}

function ConvertTo-GsmQueryResult {
    <#
    .SYNOPSIS
        Turns one SteamQuery answer from the host into the result shown to the user.
    #>
    param([Parameter(Mandatory)][string]$Server, [string]$HostName, [Parameter(Mandatory)]$Raw)
    $result = [ordered]@{
        PSTypeName = 'Gsm.QueryResult'; Name = $Server; Host = $HostName; Port = $Raw.Port; Responding = $false
        ServerName = $null; Map = $null; Players = $null; MaxPlayers = $null; PasswordRequired = $null
        Milliseconds = $Raw.Milliseconds; Error = $Raw.Error
    }
    if ($Raw.Response) {
        try {
            $info = ConvertFrom-GsmA2SInfo -Data ([Convert]::FromBase64String($Raw.Response))
            foreach ($k in 'ServerName', 'Map', 'Players', 'MaxPlayers', 'PasswordRequired') { $result[$k] = $info.$k }
            $result.Responding = $true
        }
        catch { $result.Error = $_.Exception.Message }
    }
    elseif (-not $result.Error) { $result.Error = 'Geen antwoord.' }
    [pscustomobject]$result
}
