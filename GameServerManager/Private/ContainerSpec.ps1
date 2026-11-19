# Builds the container from the game profile + the server record, so New-GameServer,
# Repair-GameServer and Update-GameServer always create the same container.

function Get-GsmVersionMethod {
    # 'Env' (version in an environment variable, e.g. Minecraft), 'FlagFile' (game updates only
    # when a flag file exists, e.g. Unturned) or $null (the profile does not manage versions).
    param([Parameter(Mandatory)]$GameProfile)
    if (-not $GameProfile.PSObject.Properties['Version'] -or -not $GameProfile.Version) { return $null }
    $GameProfile.Version.Method
}

function Test-GsmGameVersionValue {
    # Versions end up in an environment variable and a log message: keep them plain.
    param([string]$Value)
    $Value -match '^[A-Za-z0-9][A-Za-z0-9._+-]{0,39}$'
}

function Get-GsmLatestGameVersion {
    <#
    .SYNOPSIS
        Looks up the newest version of a game (profile Version.LatestUrl + LatestProperty).
    #>
    param([Parameter(Mandatory)]$GameProfile)
    $v = $GameProfile.Version
    if (-not $v.ContainsKey('LatestUrl') -or -not $v.LatestUrl) {
        throw "Game '$($GameProfile.Id)' heeft geen bron voor de nieuwste versie: geef een versie op met -GameVersion."
    }
    try { $data = Invoke-RestMethod -Uri $v.LatestUrl -TimeoutSec 20 }
    catch { throw "Kon de nieuwste versie van $($GameProfile.DisplayName) niet opvragen ($($_.Exception.Message)). Geef een versie op met -GameVersion." }
    foreach ($part in $v.LatestProperty -split '\.') { $data = $data.$part }
    if (-not (Test-GsmGameVersionValue "$data")) { throw "Onverwachte versie '$data' van $($v.LatestUrl)." }
    "$data"
}

function Resolve-GsmGameVersion {
    <#
    .SYNOPSIS
        The version a new or updated server gets: the requested one, or the newest.
        $null for games whose version is not set per server.
    #>
    param([Parameter(Mandatory)]$GameProfile, [string]$Requested)
    $method = Get-GsmVersionMethod -GameProfile $GameProfile
    if ($method -ne 'Env') {
        if ($Requested) { throw "Voor $($GameProfile.DisplayName) kan geen versie gekozen worden: de server krijgt altijd de nieuwste (bijwerken met Update-GameServer)." }
        return $null
    }
    if ($Requested) {
        if (-not (Test-GsmGameVersionValue $Requested)) { throw "Ongeldige versie '$Requested'." }
        return $Requested
    }
    Get-GsmLatestGameVersion -GameProfile $GameProfile
}

function New-GsmContainerSpec {
    <#
    .SYNOPSIS
        The container specification for HostScript.CreateContainer, from a profile and a
        server record (Name, Game, Ports, MemoryGB, GameVersion).
    .PARAMETER PlainPassword
        Only for games with PasswordEnv; the password is never stored in the record.
    #>
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile, [string]$PlainPassword)
    $environment = @{}
    if ($GameProfile.PSObject.Properties['Environment'] -and $GameProfile.Environment) {
        foreach ($k in $GameProfile.Environment.Keys) {
            $environment[$k] = Expand-GsmProfileValue -Value ([string]$GameProfile.Environment[$k]) -ServerName $Record.Name
        }
    }
    if ($GameProfile.PSObject.Properties['MemoryEnv'] -and $GameProfile.MemoryEnv) {
        $environment[$GameProfile.MemoryEnv.Name] = $GameProfile.MemoryEnv.Format -f $Record.MemoryGB
    }
    if ($PlainPassword -and $GameProfile.PSObject.Properties['PasswordEnv'] -and $GameProfile.PasswordEnv) {
        $environment[$GameProfile.PasswordEnv] = $PlainPassword
    }
    if ((Get-GsmVersionMethod -GameProfile $GameProfile) -eq 'Env' -and $Record.GameVersion) {
        $environment[$GameProfile.Version.Env] = $Record.GameVersion
    }

    # A memory limit keeps one server from starving the host and the other servers.
    $memoryLimit = $null
    if ($Record.MemoryGB) {
        $overhead = if ($GameProfile.PSObject.Properties['MemoryOverheadGB']) { [int]$GameProfile.MemoryOverheadGB } else { 1 }
        $memoryLimit = [int]$Record.MemoryGB + $overhead
    }

    @{
        ContainerName = Get-GsmContainerName $Record.Name
        Image         = $GameProfile.Image
        Volume        = Get-GsmVolumeName $Record.Name
        DataPath      = $GameProfile.DataPath
        Interactive   = [bool]($GameProfile.PSObject.Properties['Interactive'] -and $GameProfile.Interactive)
        Ports         = @(@($Record.Ports) | ForEach-Object { "$($_.HostPort):$($_.ContainerPort)/$($_.Protocol)" })
        Environment   = $environment
        MemoryLimitGB = $memoryLimit
        Labels        = @{ 'gsm.managed' = 'true'; 'gsm.server' = $Record.Name; 'gsm.game' = $Record.Game }
        Entrypoint    = if ($GameProfile.PSObject.Properties['Entrypoint']) { $GameProfile.Entrypoint } else { $null }
        Command       = if ($GameProfile.PSObject.Properties['Command']) { [string[]]@($GameProfile.Command) } else { $null }
    }
}

function Reset-GsmContainer {
    <#
    .SYNOPSIS
        Removes a server's container (if it exists) and creates it again from the profile and
        the record, keeping the data volume. The caller stops the server first and starts it after.
    #>
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile)
    $gsmHost = Get-GsmHost -Name $Record.Host
    Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.RemoveContainer -ArgumentList $Record.Container, $Record.Volume, $false | Out-Null
    $spec = New-GsmContainerSpec -Record $Record -GameProfile $GameProfile
    Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.CreateContainer -ArgumentList @(, $spec)
}

function Wait-GsmServerHealthy {
    <#
    .SYNOPSIS
        Waits until a started server shows its ready line. $true when ready, $false when the
        container stopped or the timeout passed.
    #>
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile, [int]$TimeoutSeconds = 300, [int]$PollSeconds = 5)
    $gsmHost = Get-GsmHost -Name $Record.Host
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $h = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Health -ArgumentList $Record.Container, $GameProfile.ReadyPattern
        if ($h.Ready) { return $true }
        if (-not $h.Running -or $sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) { return $false }
        Start-Sleep -Seconds $PollSeconds
    }
}

function Get-GsmStartupTimeout {
    param([Parameter(Mandatory)]$GameProfile)
    if ($GameProfile.PSObject.Properties['StartupTimeoutSeconds']) { return [int]$GameProfile.StartupTimeoutSeconds }
    [int](Get-GsmSetting).StartupTimeoutSeconds
}
