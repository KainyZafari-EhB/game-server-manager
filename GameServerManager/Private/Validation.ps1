$script:RequiredProfileKeys = @('Id', 'DisplayName', 'Image', 'DataPath', 'Ports', 'MinResources', 'ReadyPattern')

function Test-GsmGameProfile {
    <#
    .SYNOPSIS
        Returns a list of problems with a profile hashtable (empty when valid).
    #>
    param([Parameter(Mandatory)][hashtable]$GameProfile)
    $problems = [System.Collections.Generic.List[string]]::new()
    foreach ($key in $script:RequiredProfileKeys) {
        if (-not $GameProfile.ContainsKey($key) -or $null -eq $GameProfile[$key] -or "$($GameProfile[$key])" -eq '') {
            $problems.Add("ontbrekende sleutel '$key'")
        }
    }
    foreach ($p in @($GameProfile['Ports'])) {
        if ($null -eq $p) { continue }
        if ($p.Protocol -notin 'tcp', 'udp') { $problems.Add("poort '$($p.Name)': protocol moet tcp of udp zijn") }
        if ([int]$p.ContainerPort -lt 1 -or [int]$p.DefaultHostPort -lt 1) { $problems.Add("poort '$($p.Name)': ongeldig poortnummer") }
    }
    foreach ($bp in @($GameProfile['BackupPaths'])) {
        if ($null -eq $bp) { continue }
        # Paths end up in a shell command inside the helper container, so keep them plain.
        if ($bp -notmatch '^[A-Za-z0-9._][A-Za-z0-9._/-]*$' -or $bp -match '\.\.') {
            $problems.Add("BackupPaths: ongeldig pad '$bp'")
        }
    }
    if ($GameProfile['Version']) {
        $v = $GameProfile.Version
        if ($v.Method -eq 'Env') {
            if (-not $v.Env) { $problems.Add("Version: 'Env' (naam van de omgevingsvariabele) ontbreekt") }
        }
        elseif ($v.Method -eq 'FlagFile') {
            if ($v.Path -notmatch '^[A-Za-z0-9._][A-Za-z0-9._/-]*$' -or $v.Path -match '\.\.') { $problems.Add("Version: ongeldig pad '$($v.Path)'") }
        }
        else { $problems.Add("Version: Method moet 'Env' of 'FlagFile' zijn") }
    }
    if ($GameProfile['Whitelist']) {
        foreach ($k in 'File', 'PlayerPattern', 'Add', 'Remove', 'On', 'Off') {
            if (-not $GameProfile.Whitelist[$k]) { $problems.Add("Whitelist mist '$k'") }
        }
        foreach ($k in 'File', 'StateFile') {
            $f = $GameProfile.Whitelist[$k]
            if ($f -and ($f -notmatch '^[A-Za-z0-9._][A-Za-z0-9._/-]*$' -or $f -match '\.\.')) { $problems.Add("Whitelist: ongeldig pad '$f'") }
        }
        if (-not $GameProfile['Console']) { $problems.Add('Whitelist heeft een Console nodig') }
    }
    if ($GameProfile['MinResources']) {
        foreach ($r in 'MemoryGB', 'CpuCores', 'DiskGB') {
            if (-not $GameProfile.MinResources.ContainsKey($r)) { $problems.Add("MinResources mist '$r'") }
        }
    }
    , $problems
}


function Test-GsmServerName {
    param([string]$Name)
    # Used in container and volume names, so keep it Docker-safe.
    $Name -cmatch '^[a-z0-9][a-z0-9-]{1,30}$'
}

function Test-GsmResourceRequirement {
    <#
    .SYNOPSIS
        Compares a host's free resources with what a server needs.
    .OUTPUTS
        Object with Ok (bool) and Problems (user-facing explanations).
    #>
    param(
        [Parameter(Mandatory)]$Available,   # FreeMemoryGB, CpuCores, FreeDiskGB
        [Parameter(Mandatory)]$Required     # MemoryGB, CpuCores, DiskGB
    )
    $problems = [System.Collections.Generic.List[string]]::new()
    if ([double]$Available.FreeMemoryGB -lt [double]$Required.MemoryGB) {
        $problems.Add("Onvoldoende RAM: $($Available.FreeMemoryGB) GB vrij, $($Required.MemoryGB) GB nodig")
    }
    if ([int]$Available.CpuCores -lt [int]$Required.CpuCores) {
        $problems.Add("Onvoldoende CPU: $($Available.CpuCores) cores, $($Required.CpuCores) nodig")
    }
    if ([double]$Available.FreeDiskGB -lt [double]$Required.DiskGB) {
        $problems.Add("Onvoldoende schijfruimte: $($Available.FreeDiskGB) GB vrij, $($Required.DiskGB) GB nodig")
    }
    [pscustomobject]@{ Ok = ($problems.Count -eq 0); Problems = $problems.ToArray() }
}

function Resolve-GsmPortMapping {
    <#
    .SYNOPSIS
        Decides the host port for every port in a game profile.
    .DESCRIPTION
        A port the user asked for explicitly must be free, otherwise this throws.
        Without an explicit port, the profile default is used, or the next free port
        within SearchRange when the default is taken (several servers per host).
    .PARAMETER UsedPorts
        Ports already taken on the host, as "tcp/25565" strings (bound ports plus
        ports reserved by other servers of this tool, even stopped ones).
    #>
    param(
        [Parameter(Mandatory)][object[]]$ProfilePorts,
        [hashtable]$Requested = @{},
        [string[]]$UsedPorts = @(),
        [int]$SearchRange = 50
    )
    $taken = [System.Collections.Generic.HashSet[string]]::new([string[]]@($UsedPorts))
    $conflicts = [System.Collections.Generic.List[string]]::new()

    $mappings = foreach ($p in $ProfilePorts) {
        $proto = $p.Protocol.ToLower()
        if ($Requested.ContainsKey($p.Name)) {
            $port = [int]$Requested[$p.Name]
            if ($port -lt 1 -or $port -gt 65535) {
                $conflicts.Add("Poort '$($p.Name)': $port is geen geldig poortnummer")
                continue
            }
            if ($taken.Contains("$proto/$port")) {
                $conflicts.Add("Poort '$($p.Name)': $($proto.ToUpper()) $port is al in gebruik")
                continue
            }
        }
        else {
            $port = $null
            for ($candidate = [int]$p.DefaultHostPort; $candidate -lt [int]$p.DefaultHostPort + $SearchRange; $candidate++) {
                if ($candidate -le 65535 -and -not $taken.Contains("$proto/$candidate")) { $port = $candidate; break }
            }
            if ($null -eq $port) {
                $conflicts.Add("Poort '$($p.Name)': geen vrije $($proto.ToUpper())-poort gevonden vanaf $($p.DefaultHostPort)")
                continue
            }
        }
        $null = $taken.Add("$proto/$port")
        [pscustomobject]@{ Name = $p.Name; HostPort = $port; ContainerPort = [int]$p.ContainerPort; Protocol = $proto }
    }

    $unknown = @($Requested.Keys | Where-Object { $_ -notin @($ProfilePorts.Name) })
    foreach ($u in $unknown) { $conflicts.Add("Onbekende poortnaam '$u' (geldig: $(@($ProfilePorts.Name) -join ', '))") }

    if ($conflicts.Count) { throw ($conflicts -join '; ') }
    @($mappings)
}

function Get-GsmConsoleMethod {
    <#
    .SYNOPSIS
        'Exec' (command run with docker exec, e.g. rcon-cli) or $null when the game has no
        console support.
    #>
    param([Parameter(Mandatory)]$GameProfile)
    if (-not $GameProfile.PSObject.Properties['Console'] -or -not $GameProfile.Console) { return $null }
    if ($GameProfile.Console.Method -eq 'Exec') { return 'Exec' }
    $null
}

function Get-GsmConsolePrefix {
    param([Parameter(Mandatory)]$GameProfile)
    if ((Get-GsmConsoleMethod -GameProfile $GameProfile) -ne 'Exec') { return $null }
    , [string[]]@($GameProfile.Console.Command)
}

function Get-GsmProfileCommand {
    param([Parameter(Mandatory)]$GameProfile, [Parameter(Mandatory)][string]$Key)
    if ($null -eq (Get-GsmConsoleMethod -GameProfile $GameProfile)) { return $null }
    if (-not $GameProfile.PSObject.Properties['Commands'] -or -not $GameProfile.Commands) { return $null }
    if (-not $GameProfile.Commands.ContainsKey($Key)) { return $null }
    $GameProfile.Commands[$Key]
}

function Test-GsmPasswordValue {
    # Passwords end up in game config files: no spaces or quotes.
    param([string]$Value)
    $Value -match '^[A-Za-z0-9!@#%^*()_+=.,:;?~\[\]{}-]{1,64}$'
}

function Test-GsmLoginTokenValue {
    # A Steam login token is a run of letters and digits (32 hex characters today).
    param([string]$Value)
    $Value -match '^[A-Za-z0-9]{16,64}$'
}

function Expand-GsmProfileValue {
    # Replaces {ServerName} in profile values (environment, config paths).
    param([string]$Value, [Parameter(Mandatory)][string]$ServerName)
    $Value -replace '\{ServerName\}', $ServerName
}
