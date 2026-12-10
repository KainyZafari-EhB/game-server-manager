# Profile data can be a hashtable or an object, and most keys are optional. Under StrictMode a missing
# property is an error, so optional values are read through this helper ($null when missing).
function Get-GsmOptional {
    param($Object, [string]$Key)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { return $Object[$Key] }
    $p = $Object.PSObject.Properties[$Key]
    if ($p) { $p.Value } else { $null }
}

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
    # The checks below matter most for profiles made with New-GameProfile, but apply to all.
    if ($GameProfile['Id'] -and "$($GameProfile['Id'])" -cnotmatch '^[a-z0-9][a-z0-9-]{0,30}$') {
        $problems.Add("Id '$($GameProfile['Id'])': gebruik 1-31 kleine letters, cijfers of '-'")
    }
    if ($GameProfile['DisplayName'] -and ("$($GameProfile['DisplayName'])".Length -gt 60 -or "$($GameProfile['DisplayName'])" -match '[\r\n]')) {
        $problems.Add('DisplayName: maximaal 60 tekens, zonder nieuwe regel')
    }
    if ($GameProfile['Image'] -and -not (Test-GsmDockerImageName "$($GameProfile['Image'])")) {
        $problems.Add("Image '$($GameProfile['Image'])' is geen geldige Docker-imagenaam (bv. itzg/minecraft-server:latest)")
    }
    if ($GameProfile['DataPath'] -and ("$($GameProfile['DataPath'])" -notmatch '^/[A-Za-z0-9._/-]*$' -or "$($GameProfile['DataPath'])" -match '\.\.')) {
        $problems.Add("DataPath '$($GameProfile['DataPath'])' moet een absoluut pad in de container zijn (bv. /data)")
    }
    if ($GameProfile['ReadyPattern']) {
        $patternProblem = Test-GsmRegexPattern "$($GameProfile['ReadyPattern'])"
        if ($patternProblem) { $problems.Add("ReadyPattern: $patternProblem") }
    }
    if ($GameProfile['Environment']) {
        if (-not ($GameProfile['Environment'] -is [System.Collections.IDictionary])) { $problems.Add('Environment moet een hashtable zijn') }
        else {
            foreach ($k in $GameProfile['Environment'].Keys) {
                if ("$k" -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { $problems.Add("Environment: ongeldige naam '$k'") }
                if ("$($GameProfile['Environment'][$k])" -match '[\r\n]') { $problems.Add("Environment: waarde van '$k' mag geen nieuwe regel bevatten") }
            }
        }
    }
    $portNames = @()
    foreach ($p in @($GameProfile['Ports'])) {
        if ($null -eq $p) { continue }
        if ("$($p.Name)" -cnotmatch '^[a-z0-9][a-z0-9-]{0,19}$') { $problems.Add("poort '$($p.Name)': naam moet uit kleine letters, cijfers of '-' bestaan") }
        elseif ($p.Name -in $portNames) { $problems.Add("poort '$($p.Name)' komt twee keer voor") }
        $portNames += $p.Name
        if ([int]$p.ContainerPort -gt 65535 -or [int](Get-GsmOptional $p 'DefaultHostPort') -gt 65535) { $problems.Add("poort '$($p.Name)': poortnummer hoger dan 65535") }
    }
    foreach ($p in @($GameProfile['Ports'])) {
        if ($null -eq $p) { continue }
        if ($p.Protocol -notin 'tcp', 'udp') { $problems.Add("poort '$($p.Name)': protocol moet tcp of udp zijn") }
        $follows = Get-GsmOptional $p 'FollowsPort'
        if ($follows) {
            # A port that always sits at another port + Offset (no default of its own).
            $names = @($GameProfile['Ports'] | Where-Object { $_ -and -not (Get-GsmOptional $_ 'FollowsPort') } | ForEach-Object { $_.Name })
            if ($follows -notin $names) { $problems.Add("poort '$($p.Name)': FollowsPort '$follows' bestaat niet") }
            if ([int](Get-GsmOptional $p 'Offset') -lt 1 -or [int]$p.ContainerPort -lt 1) { $problems.Add("poort '$($p.Name)': ongeldig poortnummer of Offset") }
        }
        elseif ([int]$p.ContainerPort -lt 1 -or [int](Get-GsmOptional $p 'DefaultHostPort') -lt 1) { $problems.Add("poort '$($p.Name)': ongeldig poortnummer") }
    }
    foreach ($bp in @($GameProfile['BackupPaths'])) {
        if ($null -eq $bp) { continue }
        # Paths end up in a shell command inside the helper container, so keep them plain.
        if ($bp -notmatch '^[A-Za-z0-9._][A-Za-z0-9._/-]*$' -or $bp -match '\.\.') {
            $problems.Add("BackupPaths: ongeldig pad '$bp'")
        }
    }
    $query = $GameProfile['Query']
    if ($query) {
        if ((Get-GsmOptional $query 'Protocol') -ne 'A2S') { $problems.Add("Query: Protocol moet 'A2S' zijn") }
        if ((Get-GsmOptional $query 'Port') -notin @($GameProfile['Ports'] | Where-Object { $_ } | ForEach-Object { $_.Name })) {
            $problems.Add("Query: Port '$(Get-GsmOptional $query 'Port')' is geen poortnaam van het profiel")
        }
    }
    foreach ($key in 'OutputSkipPattern') {
        if ($GameProfile[$key]) {
            try { $null = [regex]::new($GameProfile[$key]) } catch { $problems.Add("${key}: geen geldige regex") }
        }
    }
    $guide = $GameProfile['InternetGuide']
    if ($guide -and $guide -cnotmatch '^[a-z0-9][a-z0-9-]*\.md$') {
        # A file name in docs/, shown as a help page: no paths.
        $problems.Add("InternetGuide: ongeldige bestandsnaam '$guide' (alleen een .md-bestand in docs/)")
    }
    $steam = $GameProfile['Steam']
    if ($steam) {
        if ("$($steam['AppId'])" -notmatch '^\d{1,10}$') { $problems.Add('Steam.AppId moet een getal zijn') }
        if ("$($steam['SteamCmd'])" -notmatch '^/[A-Za-z0-9._/-]+$') { $problems.Add('Steam.SteamCmd moet een absoluut pad in de container zijn') }
        if ($steam['User'] -and "$($steam['User'])" -notmatch '^[a-z_][a-z0-9_-]{0,31}$') { $problems.Add('Steam.User is geen geldige gebruikersnaam') }
    }
    $rec = $GameProfile['RecommendedMemoryGB']
    if ($null -ne $rec -and ("$rec" -notmatch '^\d{1,3}$' -or ($GameProfile['MinResources'] -and [int]$rec -lt [int]$GameProfile.MinResources.MemoryGB))) {
        $problems.Add('RecommendedMemoryGB moet een getal zijn, minstens MinResources.MemoryGB')
    }
    $javaHeap = $GameProfile['JavaHeap']
    if ($javaHeap) {
        foreach ($k in 'MaxEnv', 'InitEnv') {
            if (($k -eq 'MaxEnv' -or $javaHeap[$k]) -and "$($javaHeap[$k])" -notmatch '^[A-Z_][A-Z0-9_]*$') { $problems.Add("JavaHeap.$k moet de naam van een omgevingsvariabele zijn") }
        }
    }
    $catalogs = $GameProfile['Catalogs']
    if ($catalogs) {
        foreach ($c in $catalogs.Keys) {
            $d = $catalogs[$c]
            if (-not ($d -is [hashtable]) -or -not ($d['Path'] -or $d['Script'])) { $problems.Add("Catalogs '$c': geef Path (map met spelbestanden) of Script (maakt de lijst in de container)") }
        }
    }
    $ids = @{}
    foreach ($rule in @($GameProfile['OutputAlerts'] | Where-Object { $_ })) {
        if (-not ($rule -is [hashtable])) { $problems.Add('OutputAlerts: elke regel is een hashtable'); continue }
        if ("$($rule['Id'])" -notmatch '^[a-z0-9-]{1,30}$') { $problems.Add("OutputAlerts: ongeldige Id '$($rule['Id'])'") }
        elseif ($ids.ContainsKey($rule.Id)) { $problems.Add("OutputAlerts: Id '$($rule.Id)' komt twee keer voor") }
        else { $ids[$rule.Id] = $true }
        if ($rule['Level'] -notin 'WARNING', 'ERROR') { $problems.Add("OutputAlerts '$($rule['Id'])': Level moet WARNING of ERROR zijn") }
        if (-not "$($rule['Message'])".Trim()) { $problems.Add("OutputAlerts '$($rule['Id'])': Message ontbreekt") }
        foreach ($key in 'Pattern', 'Ignore') {
            if ($key -eq 'Ignore' -and -not $rule[$key]) { continue }
            try { [void][regex]::new("$($rule[$key])"); if (-not $rule[$key]) { throw 'leeg' } }
            catch { $problems.Add("OutputAlerts '$($rule['Id'])': $key is geen geldig patroon") }
        }
    }
    if ($GameProfile['MinResources']) {
        foreach ($r in 'MemoryGB', 'CpuCores', 'DiskGB') {
            if (-not $GameProfile.MinResources.Contains($r)) { $problems.Add("MinResources mist '$r'") }
        }
    }
    , $problems
}


function Test-GsmDockerImageName {
    # [registry[:port]/]name[/name...][:tag][@sha256:digest], e.g. itzg/minecraft-server:latest
    param([string]$Name)
    $Name.Length -le 255 -and
    $Name -cmatch '^(?:[a-z0-9.-]+(?::\d+)?/)?[a-z0-9]+(?:[._-]+[a-z0-9]+)*(?:/[a-z0-9]+(?:[._-]+[a-z0-9]+)*)*(?::[A-Za-z0-9_][A-Za-z0-9._-]{0,127})?(?:@sha256:[a-f0-9]{64})?$'
}

function Test-GsmRegexPattern {
    # Returns $null for a usable pattern, otherwise the reason. Patterns run over server logs
    # every monitor round, so keep them short.
    param([string]$Pattern)
    if ($Pattern.Length -gt 200) { return 'maximaal 200 tekens' }
    try { $null = [regex]::new($Pattern); $null }
    catch { "ongeldige reguliere expressie ($($_.Exception.InnerException.Message))" }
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
        A port with FollowsPort = '<name>' and Offset = n always gets that port's host port + n
        (Unturned: query port and game traffic port are two consecutive ports), so a free
        candidate must also leave its followers free.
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

    $followers = @($ProfilePorts | Where-Object { Get-GsmOptional $_ 'FollowsPort' })
    $mappings = foreach ($p in @($ProfilePorts | Where-Object { -not (Get-GsmOptional $_ 'FollowsPort') })) {
        $proto = $p.Protocol.ToLower()
        $mine = @($followers | Where-Object { (Get-GsmOptional $_ 'FollowsPort') -eq $p.Name })
        # Free = this port and all ports that follow it.
        $isFree = {
            param([int]$Base)
            if ($taken.Contains("$proto/$Base")) { return $false }
            foreach ($f in $mine) {
                $fp = $Base + [int](Get-GsmOptional $f 'Offset')
                if ($fp -gt 65535 -or $taken.Contains("$($f.Protocol.ToLower())/$fp")) { return $false }
            }
            $true
        }
        if ($Requested.ContainsKey($p.Name)) {
            $port = [int]$Requested[$p.Name]
            if ($port -lt 1 -or $port -gt 65535) {
                $conflicts.Add("Poort '$($p.Name)': $port is geen geldig poortnummer")
                continue
            }
            if (-not (& $isFree $port)) {
                $also = if ($mine.Count) { " (of de poort erna, die het spel ook gebruikt)" } else { '' }
                $conflicts.Add("Poort '$($p.Name)': $($proto.ToUpper()) $port is al in gebruik$also")
                continue
            }
        }
        else {
            $port = $null
            for ($candidate = [int]$p.DefaultHostPort; $candidate -lt [int]$p.DefaultHostPort + $SearchRange; $candidate++) {
                if ($candidate -le 65535 -and (& $isFree $candidate)) { $port = $candidate; break }
            }
            if ($null -eq $port) {
                $conflicts.Add("Poort '$($p.Name)': geen vrije $($proto.ToUpper())-poort gevonden vanaf $($p.DefaultHostPort)")
                continue
            }
        }
        $null = $taken.Add("$proto/$port")
        [pscustomobject]@{ Name = $p.Name; HostPort = $port; ContainerPort = [int]$p.ContainerPort; Protocol = $proto }
        foreach ($f in $mine) {
            $fp = $port + [int](Get-GsmOptional $f 'Offset'); $fproto = $f.Protocol.ToLower()
            $null = $taken.Add("$fproto/$fp")
            [pscustomobject]@{ Name = $f.Name; HostPort = $fp; ContainerPort = [int]$f.ContainerPort; Protocol = $fproto }
        }
    }

    $unknown = @($Requested.Keys | Where-Object { $_ -notin @($ProfilePorts | Where-Object { -not (Get-GsmOptional $_ 'FollowsPort') } | ForEach-Object { $_.Name }) })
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
