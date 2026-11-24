# Ready-made console actions ("buttons") per game, e.g. Unturned "Item geven".
# The actions themselves are data in the game profile (Actions); these functions check the
# values and turn them into one console command.

# Profile data can be a hashtable or an object, and most keys are optional. Under StrictMode a missing
# property is an error, so optional values are read through this helper ($null when missing).
function Get-GsmOptional {
    param($Object, [string]$Key)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { return $Object[$Key] }
    $p = $Object.PSObject.Properties[$Key]
    if ($p) { $p.Value } else { $null }
}

function Get-GameServerAction {
    <#
    .SYNOPSIS
        Lists the ready-made actions (buttons) for a server's game.
    .DESCRIPTION
        Available is $false with a Reason when an action cannot be used now, e.g. it needs
        cheats and cheats are off for this server.
    .EXAMPLE
        Get-GameServerAction -Name vrienden | Format-Table Id, Label, Available
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][string]$Name)
    $rec = Get-GsmServerRecord -Name $Name
    if (-not $rec) { throw "Onbekende server '$Name'." }
    $gameProfile = Get-GameProfile -Id $rec.Game
    if (-not ($gameProfile.PSObject.Properties['Actions'] -and $gameProfile.Actions)) { return }
    $cheats = [bool]$rec.Cheats
    foreach ($a in $gameProfile.Actions) {
        $needsCheats = [bool](Get-GsmOptional $a 'NeedsCheats')
        [pscustomobject]@{
            Id          = $a.Id
            Group       = Get-GsmOptional $a 'Group'
            Label       = $a.Label
            Description = Get-GsmOptional $a 'Description'
            Template    = $a.Template
            Fields      = @(Get-GsmOptional $a 'Fields' | Where-Object { $_ })
            Confirm     = Get-GsmOptional $a 'Confirm'
            NeedsCheats = $needsCheats
            Available   = -not ($needsCheats -and -not $cheats)
            Reason      = if ($needsCheats -and -not $cheats) { 'Hiervoor moeten cheats aan staan.' } else { $null }
        }
    }
}

function ConvertTo-GsmActionCommand {
    <#
    .SYNOPSIS
        Checks the values for an action and fills in its command template.
    .DESCRIPTION
        Values may not contain '/' or line breaks: '/' separates the arguments of a command
        (Unturned) and a line break would start a second command.
        A catalog value may be an ID, "Name (ID)" from the suggestion list, or a name.
    #>
    param(
        [Parameter(Mandatory)]$Action,
        [hashtable]$Values = @{},
        # Catalog name -> list of entries with Id and Name.
        [hashtable]$Catalogs = @{}
    )
    $command = $Action.Template
    foreach ($f in @(Get-GsmOptional $Action 'Fields' | Where-Object { $_ })) {
        $min = Get-GsmOptional $f 'Min'; $max = Get-GsmOptional $f 'Max'
        $raw = if ($Values.ContainsKey($f.Name) -and "$($Values[$f.Name])".Trim()) { "$($Values[$f.Name])".Trim() } else { "$(Get-GsmOptional $f 'Default')" }
        if (-not $raw) { throw "Vul '$($f.Label)' in." }
        if ($raw -match '[/\r\n]') { throw "'$($f.Label)' mag geen '/' of regeleinde bevatten." }
        $value = switch (Get-GsmOptional $f 'Type') {
            'number' {
                $n = 0
                if (-not [int]::TryParse($raw, [ref]$n)) { throw "'$($f.Label)' moet een getal zijn." }
                if (($null -ne $min -and $n -lt $min) -or ($null -ne $max -and $n -gt $max)) { throw "'$($f.Label)' moet tussen $min en $max liggen." }
                "$n"
            }
            'choice' {
                $allowed = @(Get-GsmOptional $f 'Options' | ForEach-Object { Get-GsmOptional $_ 'Value' })
                if ($raw -notin $allowed) { throw "Ongeldige keuze voor '$($f.Label)'." }
                $raw
            }
            'catalog' {
                if ($raw -match '^\d+$') { $raw }
                elseif ($raw -match '\((\d+)\)$') { $Matches[1] }
                else {
                    # A name: use the ID when exactly one entry has this name, otherwise let the game look it up.
                    $hits = @($Catalogs[(Get-GsmOptional $f 'Catalog')] | Where-Object { $_.Name -eq $raw -and $_.Id })
                    if ($hits.Count -eq 1) { "$($hits[0].Id)" } else { $raw }
                }
            }
            default {
                $limit = if ($max) { [int]$max } else { 64 }
                if ($raw.Length -gt $limit) { throw "'$($f.Label)' mag maximaal $limit tekens zijn." }
                $raw
            }
        }
        $command = $command.Replace("{$($f.Name)}", $value)
    }
    $command
}

function Invoke-GameServerAction {
    <#
    .SYNOPSIS
        Runs a ready-made action on a running server and returns the server's answer.
    .EXAMPLE
        Invoke-GameServerAction -Name vrienden -Action give -Values @{ player = 'Kainy'; item = 'Military Knife'; amount = 1 }
    .EXAMPLE
        Invoke-GameServerAction vrienden day
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, Position = 1)][string]$Action,
        [hashtable]$Values = @{}
    )
    $a = Get-GameServerAction -Name $Name | Where-Object Id -eq $Action
    if (-not $a) { throw "Onbekende actie '$Action' voor server '$Name'." }
    if (-not $a.Available) { throw "$($a.Label): $($a.Reason) Zet ze aan op de pagina van de server (de server herstart dan)." }
    $catalogs = @{}
    foreach ($c in @($a.Fields | Where-Object { (Get-GsmOptional $_ 'Type') -eq 'catalog' } | ForEach-Object { Get-GsmOptional $_ 'Catalog' } | Select-Object -Unique)) {
        $catalogs[$c] = @(try { Get-GameServerCatalog -Name $Name -Catalog $c } catch { Write-Verbose $_.Exception.Message })
    }
    $command = ConvertTo-GsmActionCommand -Action $a -Values $Values -Catalogs $catalogs
    if (-not $PSCmdlet.ShouldProcess($Name, "$($a.Label): $command")) { return }
    Send-GameServerCommand -Name $Name -Command $command
}

function Get-GameServerCatalog {
    <#
    .SYNOPSIS
        Lists the names a game knows for an action field, e.g. all Unturned items with their ID.
    .DESCRIPTION
        Read from the game files on the server's host and kept for a day in <config>/cache, because
        reading takes a few seconds. Empty until the server has started once (the game downloads then).
    .EXAMPLE
        Get-GameServerCatalog -Name vrienden -Catalog item | Where-Object Name -like '*knife*'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, Position = 1)][string]$Catalog,
        [switch]$Refresh
    )
    $rec = Get-GsmServerRecord -Name $Name
    if (-not $rec) { throw "Onbekende server '$Name'." }
    $gameProfile = Get-GameProfile -Id $rec.Game
    $def = Get-GsmOptional (Get-GsmOptional $gameProfile 'Catalogs') $Catalog
    if (-not $def) { throw "Game '$($rec.Game)' heeft geen lijst '$Catalog'." }

    $cacheDir = Join-Path (Get-GsmPath -Name Root) 'cache'
    $cacheFile = Join-Path $cacheDir "$Name-$Catalog.json"
    if (-not $Refresh -and (Test-Path $cacheFile) -and (Get-Item $cacheFile).LastWriteTime -gt (Get-Date).AddDays(-1)) {
        return @(Get-Content $cacheFile -Raw | ConvertFrom-Json)
    }
    $lines = Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $rec.Host) -ScriptBlock $script:HostScript.CatalogList `
        -ArgumentList $rec.Volume, $def.Path, (Get-GsmSetting).Backup.HelperImage
    $entries = @(foreach ($line in $lines) {
        # "ID 1196 Name Handcuffs Key"; the ID is missing for some newer assets (the name still works).
        if ("$line" -match '^(?:ID\s+(\d+)\s+)?\W{0,3}Name\s+(.+)$') {
            [pscustomobject]@{ Id = $(if ($Matches[1]) { [int]$Matches[1] } else { $null }); Name = $Matches[2].Trim() }
        }
    }) | Sort-Object Name, Id
    if ($entries.Count) {
        New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
        ConvertTo-Json -InputObject @($entries) -Depth 3 | Set-Content -Path $cacheFile -Encoding UTF8
    }
    $entries
}

function Set-GameServerCheatMode {
    <#
    .SYNOPSIS
        Turns cheats on or off for a server (Unturned: needed to give items, vehicles and experience).
    .DESCRIPTION
        The game reads this setting at start, so a running server must restart (-Restart).
        With cheats on, admins in the game can also use cheat commands in the chat.
    .EXAMPLE
        Set-GameServerCheatMode -Name vrienden -Enabled $true -Restart
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, Position = 1)][bool]$Enabled,
        [switch]$Restart
    )
    $rec = Get-GsmServerRecord -Name $Name
    if (-not $rec) { throw "Onbekende server '$Name'." }
    $gameProfile = Get-GameProfile -Id $rec.Game
    if (-not ($gameProfile.PSObject.Properties['CheatsFile'] -and $gameProfile.CheatsFile)) { throw "Game '$($rec.Game)' heeft geen cheats-instelling." }
    $what = if ($Enabled) { 'Cheats aanzetten' } else { 'Cheats uitzetten' }
    if (-not $PSCmdlet.ShouldProcess($Name, $what)) { return }

    $cf = $gameProfile.CheatsFile
    $path = Expand-GsmProfileValue -Value $cf.Path -ServerName $Name
    $helper = (Get-GsmSetting).Backup.HelperImage
    $gsmHost = Get-GsmHost -Name $rec.Host
    if ($Enabled) { Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.SetConfigLine -ArgumentList $rec.Volume, $path, $cf.Key, '', $helper | Out-Null }
    else { Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.RemoveConfigLine -ArgumentList $rec.Volume, $path, $cf.Key, $helper | Out-Null }
    $rec.Cheats = $Enabled
    Save-GsmServerRecord -Record $rec
    Write-GsmLog -Message "Cheats $(if ($Enabled) { 'aangezet' } else { 'uitgezet' }) voor '$Name'" -HostName $rec.Host -Server $Name -Action 'SetCheats' -Result 'Success'

    $running = (Get-GameServer -Name $Name).Status -in 'Running', 'Recovered'
    if ($running -and $Restart) {
        Stop-GameServer -Name $Name | Out-Null
        Start-GameServer -Name $Name | Out-Null
    }
    elseif ($running) {
        Write-Warning "De wijziging wordt pas gebruikt na een herstart van '$Name'."
    }
}
