# Script blocks that run ON a host (locally or via Remoting).
# Rules: self-contained, no module functions, Windows PowerShell 5.1 compatible
# (no ternary, no ??, no -Parallel), and throw on docker failures.

$script:HostScript = @{}

$script:HostScript.DockerVersion = {
    $v = & docker version --format '{{.Server.Version}}' 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Docker niet bereikbaar: $($v | Out-String)" }
    "$v".Trim()
}

$script:HostScript.Resources = {
    $onWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
    if ($onWindows) {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem
        $freeMemBytes = [double]$os.FreePhysicalMemory * 1KB
        $totalMemBytes = [double]$os.TotalVisibleMemorySize * 1KB
        $diskPath = $env:SystemDrive + '\'
    }
    else {
        $line = Get-Content '/proc/meminfo' | Where-Object { $_ -like 'MemAvailable:*' }
        $freeMemBytes = [double](($line -split '\s+')[1]) * 1KB
        $totalLine = Get-Content '/proc/meminfo' | Where-Object { $_ -like 'MemTotal:*' }
        $totalMemBytes = [double](($totalLine -split '\s+')[1]) * 1KB
        $diskPath = '/'
        $root = & docker info --format '{{.DockerRootDir}}' 2>$null
        if ($LASTEXITCODE -eq 0 -and $root -and (Test-Path "$root".Trim())) { $diskPath = "$root".Trim() }
    }
    $drive = New-Object System.IO.DriveInfo -ArgumentList $diskPath
    [pscustomobject]@{
        FreeMemoryGB = [math]::Round($freeMemBytes / 1GB, 1)
        TotalMemoryGB = [math]::Round($totalMemBytes / 1GB, 1)
        CpuCores     = [Environment]::ProcessorCount
        FreeDiskGB   = [math]::Round($drive.AvailableFreeSpace / 1GB, 1)
    }
}

# Returns the ports currently bound on the host as "tcp/25565" strings.
$script:HostScript.UsedPorts = {
    $onWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
    $used = New-Object System.Collections.Generic.List[string]
    if ($onWindows) {
        foreach ($c in Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue) { $used.Add("tcp/$($c.LocalPort)") }
        foreach ($u in Get-NetUDPEndpoint -ErrorAction SilentlyContinue) { $used.Add("udp/$($u.LocalPort)") }
    }
    else {
        # Read the kernel tables directly (no dependency on ss/netstat). Columns:
        # "sl local_address rem_address st ..."; port is hex after the colon, st 0A = LISTEN.
        foreach ($proto in 'tcp', 'tcp6', 'udp', 'udp6') {
            $file = "/proc/net/$proto"
            if (-not (Test-Path $file)) { continue }
            foreach ($line in (Get-Content $file | Select-Object -Skip 1)) {
                $parts = "$line".Trim() -split '\s+'
                if ($parts.Count -lt 4) { continue }
                if ($proto -like 'tcp*' -and $parts[3] -ne '0A') { continue }
                $port = [Convert]::ToInt32(($parts[1] -split ':')[-1], 16)
                $used.Add("$($proto.Substring(0, 3))/$port")
            }
        }
    }
    # Docker-published ports (covers Docker Desktop, where the OS may not show them).
    foreach ($line in (& docker ps --format '{{.Ports}}' 2>$null)) {
        foreach ($m in [regex]::Matches("$line", ':(\d+)->\d+/(tcp|udp)')) {
            $used.Add("$($m.Groups[2].Value)/$($m.Groups[1].Value)")
        }
    }
    $used | Sort-Object -Unique
}

# Spec: ContainerName, Image, Volume, DataPath, Ports (array "host:container/proto"),
#       Environment (hashtable), Labels (hashtable), Interactive (bool),
#       Entrypoint (string, optional), Command (string[], optional), Pull (bool, default true),
#       KeepAs (string, optional: extra tag for the image, e.g. gsm-image/<server>:current)
$script:HostScript.CreateContainer = {
    param($Spec)
    # Pull = $false: a local image (e.g. the copy kept to roll back an update). A pull that fails
    # for an image the host already has (offline, or an image built on the host) is not fatal.
    if (-not $Spec.ContainsKey('Pull') -or $Spec.Pull) {
        $pull = & docker pull $Spec.Image 2>&1
        if ($LASTEXITCODE -ne 0) {
            $null = & docker image inspect $Spec.Image 2>&1
            if ($LASTEXITCODE -ne 0) { throw "docker pull $($Spec.Image) mislukt: $($pull | Out-String)" }
        }
    }

    $a = @('create', '--name', $Spec.ContainerName, '--restart', 'no',
        '-v', ($Spec.Volume + ':' + $Spec.DataPath))
    # Keep stdin open (no TTY) so console commands can be piped in with docker attach.
    if ($Spec.Interactive) { $a += '-i' }
    foreach ($p in $Spec.Ports) { $a += @('-p', $p) }
    foreach ($k in $Spec.Environment.Keys) { $a += @('-e', ($k + '=' + $Spec.Environment[$k])) }
    foreach ($k in $Spec.Labels.Keys) { $a += @('--label', ($k + '=' + $Spec.Labels[$k])) }
    if ($Spec.Entrypoint) { $a += @('--entrypoint', $Spec.Entrypoint) }
    $a += $Spec.Image
    if ($Spec.Command) { $a += @($Spec.Command) }

    $out = & docker @a 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker create mislukt: $($out | Out-String)" }
    # A tag of its own keeps the image this server uses on the host, also when the image's normal
    # tag moves to a newer version (Docker may then delete the old one): needed for a rollback.
    if ($Spec.ContainsKey('KeepAs') -and $Spec.KeepAs) {
        $null = & docker tag $Spec.Image $Spec.KeepAs 2>&1
    }
    "$out".Trim()
}

$script:HostScript.StartContainer = {
    param([string[]]$Names)
    foreach ($n in $Names) {
        $out = & docker start $n 2>&1
        if ($LASTEXITCODE -ne 0) { throw "docker start $n mislukt: $($out | Out-String)" }
    }
}

$script:HostScript.StopContainer = {
    param([string[]]$Names, [int]$TimeoutSeconds)
    foreach ($n in $Names) {
        $out = & docker stop -t $TimeoutSeconds $n 2>&1
        if ($LASTEXITCODE -ne 0) { throw "docker stop $n mislukt: $($out | Out-String)" }
    }
}

# Contents of one file in a server's volume (read-only), or $null when it does not exist.
# Path comes from the game profile, never from user input.
$script:HostScript.ReadVolumeFile = {
    param([string]$Volume, [string]$Path, [string]$HelperImage)
    $out = & docker run --rm -v ($Volume + ':/data:ro') -e ('P=' + $Path) $HelperImage sh -c 'set -f; if [ -f /data/$P ]; then cat /data/$P; else echo __GSM_NO_FILE__; fi' 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Bestand lezen mislukt: $(($out | Out-String).Trim())" }
    $text = ($out | ForEach-Object { "$_" }) -join [Environment]::NewLine
    if ($text.Trim() -eq '__GSM_NO_FILE__') { return $null }
    $text
}

# $true when the volume already exists (e.g. a server recreated with its kept world).
$script:HostScript.VolumeExists = {
    param([string]$Volume)
    [bool](& docker volume ls --filter "name=^$Volume$" --format '{{.Name}}' 2>&1)
}

$script:HostScript.RemoveContainer = {
    param([string]$Name, [string]$Volume, [bool]$RemoveVolume, [string[]]$UntagImages)
    $exists = & docker ps -a --filter "name=^$Name$" --format '{{.Names}}' 2>&1
    if ($exists) {
        $out = & docker rm -f $Name 2>&1
        if ($LASTEXITCODE -ne 0) { throw "docker rm $Name mislukt: $($out | Out-String)" }
    }
    if ($RemoveVolume) {
        $vol = & docker volume ls --filter "name=^$Volume$" --format '{{.Name}}' 2>&1
        if ($vol) {
            $out = & docker volume rm $Volume 2>&1
            if ($LASTEXITCODE -ne 0) { throw "docker volume rm $Volume mislukt: $($out | Out-String)" }
        }
    }
    # The server's own image tags (gsm-image/<server>:current/previous); errors do not matter.
    foreach ($tag in @($UntagImages)) {
        if ($tag) { $null = & docker rmi $tag 2>&1 }
    }
}

# Returns the state of every container managed by this tool on the host.
$script:HostScript.ContainerState = {
    $ids = & docker ps -a -q --filter 'label=gsm.managed=true' 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker ps mislukt: $($ids | Out-String)" }
    if (-not $ids) { return }
    $json = & docker inspect @($ids) 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker inspect mislukt: $($json | Out-String)" }
    foreach ($c in (($json | Out-String) | ConvertFrom-Json)) {
        [pscustomobject]@{
            Server     = $c.Config.Labels.'gsm.server'
            Container  = $c.Name.TrimStart('/')
            Running    = [bool]$c.State.Running
            Status     = $c.State.Status
            ExitCode   = [int]$c.State.ExitCode
            StartedAt  = $c.State.StartedAt
            FinishedAt = $c.State.FinishedAt
        }
    }
}

# Is the container running, and did the "ready" line appear since it last started?
$script:HostScript.Health = {
    param([string]$Name, [string]$ReadyPattern)
    $json = & docker inspect $Name 2>&1
    if ($LASTEXITCODE -ne 0) {
        return [pscustomobject]@{ Exists = $false; Running = $false; Ready = $false; ExitCode = $null }
    }
    $state = (($json | Out-String) | ConvertFrom-Json)[0].State
    $ready = $false
    if ($state.Running) {
        # The start time as Docker's own text: ConvertFrom-Json turns a time with at most 7 decimals
        # into a [datetime], and that would reach docker in the local notation, which it refuses.
        $since = "$(& docker inspect -f '{{.State.StartedAt}}' $Name 2>$null)".Trim()
        $logs = & docker logs --since $since $Name 2>&1 | Out-String
        $ready = [regex]::IsMatch($logs, $ReadyPattern)
    }
    [pscustomobject]@{ Exists = $true; Running = [bool]$state.Running; Ready = $ready; ExitCode = [int]$state.ExitCode }
}

# Runs a console command inside the container, e.g. docker exec gsm-x rcon-cli save-all.
# With WaitMilliseconds > 0 the answer is read from the server log instead (games that print
# their reply to the console, like Unturned).
$script:HostScript.ExecCommand = {
    param([string]$Container, [string[]]$Prefix, [string]$Command, [int]$WaitMilliseconds)
    $since = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $out = & docker exec $Container @Prefix $Command 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Commando '$Command' mislukt: $(($out | Out-String).Trim())" }
    if ($WaitMilliseconds -le 0) { return ($out | Out-String).Trim() }
    Start-Sleep -Milliseconds $WaitMilliseconds
    # Strip terminal colour/control codes (ESC[..m, ESC[6n) and carriage returns. Leave out the
    # echo of the typed command (the terminal repeats it, sometimes without its first letters).
    # A slow answer is waited for up to 4 more seconds, so it doesn't end up under the next command.
    $esc = [char]27
    $deadline = (Get-Date).AddSeconds(4)
    do {
        $lines = @(& docker logs --since $since $Container 2>&1 | ForEach-Object { ("$_" -replace "$esc\[[0-9;?]*[A-Za-z]", '').Trim() } |
            Where-Object { $_ -and $_ -notmatch 'Shader|subshaders' -and -not ($_.Length -ge 2 -and $Command.EndsWith($_)) })
        if ($lines.Count) { break }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    $lines -join [Environment]::NewLine
}

# Name list from the game files (e.g. Unturned items): for each folder under Path with an
# English.dat, prints "ID <n> Name <text>" from <folder>.dat and English.dat. Parsed by the caller.
$script:HostScript.CatalogList = {
    param([string]$Volume, [string]$Path, [string]$HelperImage)
    $sh = 'set -f; cd /data/$P 2>/dev/null || exit 0; for e in $(find . -name English.dat); do d=${e%/English.dat}; ' +
          'i=$(find $d -maxdepth 1 -name *.dat ! -name English.dat -exec grep -h -m1 ^ID[[:space:]] {} + | head -1); ' +
          'n=$(grep -m1 -E ^.?.?.?Name[[:space:]] $e); echo $i $n; done | tr -d \\r'
    $out = & docker run --rm -v ($Volume + ':/data:ro') -e ('P=' + $Path) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Lijst lezen mislukt: $(($out | Out-String).Trim())" }
    $out | ForEach-Object { "$_" }
}

# A name list made by a script inside the running container (Minecraft: its item registry).
# The script travels base64-encoded: any quotes in it survive, also through Windows PowerShell 5.1.
$script:HostScript.CatalogExec = {
    param([string]$Container, [string]$Script, [string]$User)
    $b = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Script))
    $a = @('exec')
    if ($User) { $a += @('-u', $User) }
    $a += @('-e', ('GSMB=' + $b), $Container, 'sh', '-c', 'echo $GSMB | base64 -d | sh')
    $out = & docker @a 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Lijst maken mislukt: $(($out | Select-Object -Last 5 | Out-String).Trim())" }
    $out | ForEach-Object { "$_" }
}

# --- Backups -------------------------------------------------------------------
# Backups live in a Docker volume on the host (/backups/<server>/<file>.tar.gz) and a
# small helper container runs tar. This works the same on Windows and Linux hosts.
# The sh scripts avoid double quotes on purpose: Windows PowerShell 5.1 mangles them
# when passing arguments to native programs. All values are validated beforehand.

$script:HostScript.BackupCreate = {
    param([string]$Volume, [string]$BackupVolume, [string]$Server, [string]$FileName, [string[]]$Paths, [string]$HelperImage)
    $sh = 'mkdir -p /backups/$S && cd /data && set -- && for p in $PATHS; do if [ -e $p ]; then set -- $@ $p; fi; done; ' +
          'if [ $# -eq 0 ]; then exit 3; fi; tar czf /backups/$S/$F $@ && stat -c %s /backups/$S/$F'
    $out = & docker run --rm -v ($Volume + ':/data:ro') -v ($BackupVolume + ':/backups') `
        -e ('S=' + $Server) -e ('F=' + $FileName) -e ('PATHS=' + ($Paths -join ' ')) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -eq 3) { throw 'Geen data gevonden om te back-uppen (is de server al eens gestart?)' }
    if ($LASTEXITCODE -ne 0) { throw "Back-up mislukt: $(($out | Out-String).Trim())" }
    [long]("$(@($out)[-1])".Trim())
}

# Returns lines "<file> <size in bytes>".
$script:HostScript.BackupList = {
    param([string]$BackupVolume, [string]$Server, [string]$HelperImage)
    $sh = 'if [ -d /backups/$S ]; then cd /backups/$S && for f in *.tar.gz; do if [ -e $f ]; then echo $f $(stat -c %s $f); fi; done; fi'
    $out = & docker run --rm -v ($BackupVolume + ':/backups:ro') -e ('S=' + $Server) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Back-ups oplijsten mislukt: $(($out | Out-String).Trim())" }
    $out | ForEach-Object { "$_" } | Where-Object { $_ -match '\.tar\.gz \d+$' }
}

$script:HostScript.BackupDelete = {
    param([string]$BackupVolume, [string]$Server, [string[]]$Files, [bool]$All, [string]$HelperImage)
    if ($All) { $sh = 'rm -rf /backups/$S' } else { $sh = 'cd /backups/$S && rm -f $FILES' }
    $out = & docker run --rm -v ($BackupVolume + ':/backups') -e ('S=' + $Server) -e ('FILES=' + ($Files -join ' ')) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Back-ups verwijderen mislukt: $(($out | Out-String).Trim())" }
}

# Replaces the backed-up paths in the data volume with the contents of the backup.
$script:HostScript.BackupRestore = {
    param([string]$Volume, [string]$BackupVolume, [string]$Server, [string]$FileName, [string[]]$Paths, [string]$HelperImage)
    $whole = '0'
    if ($Paths -contains '.') { $whole = '1' }
    $sh = 'test -f /backups/$S/$F || exit 4; ' +
          'if [ $WHOLE = 1 ]; then find /data -mindepth 1 -delete; else for p in $PATHS; do rm -rf /data/$p; done; fi; ' +
          'tar xzf /backups/$S/$F -C /data'
    $out = & docker run --rm -v ($Volume + ':/data') -v ($BackupVolume + ':/backups:ro') `
        -e ('S=' + $Server) -e ('F=' + $FileName) -e ('PATHS=' + ($Paths -join ' ')) -e ('WHOLE=' + $whole) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -eq 4) { throw "Back-upbestand '$FileName' niet gevonden op de host." }
    if ($LASTEXITCODE -ne 0) { throw "Restore mislukt: $(($out | Out-String).Trim())" }
}

# --- Monitoring -----------------------------------------------------------------
# One call per host checks all its servers. Items: Container, ReadyPattern, KnownReadyStart.
# When the server was already seen ready for this same start (KnownReadyStart), the logs
# are not read again, so long-running servers stay cheap to check.
$script:HostScript.MonitorState = {
    param([object[]]$Items)
    foreach ($i in $Items) {
        $json = & docker inspect $i.Container 2>$null
        if ($LASTEXITCODE -ne 0) {
            [pscustomobject]@{ Container = $i.Container; Exists = $false; Running = $false; Ready = $false; ExitCode = $null; StartedAt = $null; UptimeSeconds = $null }
            continue
        }
        $st = (($json | Out-String) | ConvertFrom-Json)[0].State
        $startedText = "$($st.StartedAt)"
        if ($st.StartedAt -is [datetime]) { $startedText = $st.StartedAt.ToUniversalTime().ToString('o') }
        $ready = $false
        $uptime = $null
        if ($st.Running) {
            $started = [DateTimeOffset]::Parse(($startedText -replace '(\.\d{7})\d+', '$1'), [Globalization.CultureInfo]::InvariantCulture)
            $uptime = [int]([DateTimeOffset]::UtcNow - $started).TotalSeconds
            if ($i.KnownReadyStart -and $i.KnownReadyStart -eq $startedText) {
                $ready = $true
            }
            else {
                $logs = & docker logs --since $startedText $i.Container 2>&1 | Out-String
                $ready = [regex]::IsMatch($logs, $i.ReadyPattern)
            }
        }
        [pscustomobject]@{
            Container = $i.Container; Exists = $true; Running = [bool]$st.Running; Ready = $ready
            ExitCode = [int]$st.ExitCode; StartedAt = $startedText; UptimeSeconds = $uptime
        }
    }
}

# Removes the "Key ..." line from a config file inside the data volume (if present).
$script:HostScript.RemoveConfigLine = {
    param([string]$Volume, [string]$Path, [string]$Key, [string]$HelperImage)
    $sh = 'set -f; [ -f /data/$P ] || exit 0; grep -v -e ^$K\  -e ^$K\$ /data/$P > /tmp/c; cat /tmp/c > /data/$P'
    $out = & docker run --rm -v ($Volume + ':/data') -e ('P=' + $Path) -e ('K=' + $Key) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Configuratie aanpassen mislukt: $(($out | Out-String).Trim())" }
}

# Last match of a regex in the log of the current run (since the container started); returns
# the first group, e.g. the Server Code. $null when not found (yet).
# With Since (UTC time), only log lines written after that moment count.
$script:HostScript.LogMatch = {
    param([string]$Container, [string]$Pattern, [string]$Since)
    $started = & docker inspect -f '{{.State.StartedAt}}' $Container 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Container $Container niet gevonden" }
    if ($Since) { $started = $Since }
    $esc = [char]27
    $found = $null
    foreach ($line in (& docker logs --since ("$started".Trim()) $Container 2>&1)) {
        $m = [regex]::Match(("$line" -replace "$esc\[[0-9;?]*[A-Za-z]", ''), $Pattern)
        if ($m.Success) { $found = $m.Groups[1].Value }
    }
    $found
}

# The host's own IPv4 addresses in the local network (no loopback, no Docker bridges).
$script:HostScript.Addresses = {
    [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
        Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' -and $_.Name -notmatch '^(docker|br-|veth|vEthernet)' } |
        ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
        Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } |
        ForEach-Object { $_.Address.ToString() }
}

# Sets "Key value" in a config file inside the data volume (replaces an existing Key line).
# The value is passed as an env var and only used unquoted with globbing off, so it is
# never interpreted by the shell; callers only allow values without spaces.
$script:HostScript.SetConfigLine = {
    param([string]$Volume, [string]$Path, [string]$Key, [string]$Value, [string]$HelperImage)
    $sh = 'set -f; mkdir -p /data/$(dirname $P) && touch /data/$P && grep -v -e ^$K\  -e ^$K\$ /data/$P > /tmp/c; echo $K $V >> /tmp/c && cat /tmp/c > /data/$P && chmod 666 /data/$P'
    $out = & docker run --rm -v ($Volume + ':/data') -e ('P=' + $Path) -e ('K=' + $Key) -e ('V=' + $Value) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Configuratie schrijven mislukt: $(($out | Out-String).Trim())" }
}

# Recent output of a server (its console log), for the live view. Lines start with Docker's own
# timestamp ("2026-12-09T10:00:00.123456789Z text"), so the caller can ask only for newer lines.
# Since: a Docker timestamp ('' = from the start); Tail: at most this many lines.
# New output lines of several containers in one call (the monitor looks for warnings in them).
# Items: Container, Since (Docker timestamp, inclusive; empty = from the end), Tail (at most).
$script:HostScript.OutputSince = {
    param([object[]]$Items)
    foreach ($i in $Items) {
        $a = @('logs', '--timestamps', '--tail', [string]$i.Tail)
        if ($i.Since) { $a += @('--since', [string]$i.Since) }
        $out = & docker @a $i.Container 2>&1
        [pscustomobject]@{ Container = $i.Container; Ok = ($LASTEXITCODE -eq 0); Lines = @($out | ForEach-Object { [string]$_ }) }
    }
}

$script:HostScript.Output = {
    param([string]$Container, [string]$Since, [int]$Tail)
    $a = @('logs', '--timestamps', '--tail', "$Tail")
    if ($Since) { $a += @('--since', $Since) }
    $out = & docker @a $Container 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Output lezen mislukt: $(($out | Out-String).Trim())" }
    $out | ForEach-Object { "$_" }
}

# Steam server query (A2S_INFO) to ports of this host itself (127.0.0.1), the way the server list
# in a game asks a server for its name and players. Asking from the host avoids firewalls between
# the control node and the host. A server may answer with a challenge first (0x41): then the
# question is sent again with those 4 bytes. Returns the raw answer as base64 per port; the
# caller reads it. No answer within the timeout = Error.
$script:HostScript.SteamQuery = {
    param([int[]]$Ports, [int]$TimeoutMilliseconds)
    $request = [byte[]](@(0xFF, 0xFF, 0xFF, 0xFF, 0x54) + [Text.Encoding]::ASCII.GetBytes('Source Engine Query' + [char]0))
    foreach ($port in $Ports) {
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.ReceiveTimeout = $TimeoutMilliseconds
        $sw = [Diagnostics.Stopwatch]::StartNew()
        try {
            $udp.Connect('127.0.0.1', $port)
            [void]$udp.Send($request, $request.Length)
            $ep = New-Object System.Net.IPEndPoint ([System.Net.IPAddress]::Any, 0)
            $data = $udp.Receive([ref]$ep)
            if ($data.Length -ge 9 -and $data[4] -eq 0x41) {
                $again = [byte[]](@($request) + @($data[5..8]))
                [void]$udp.Send($again, $again.Length)
                $data = $udp.Receive([ref]$ep)
            }
            [pscustomobject]@{ Port = $port; Response = [Convert]::ToBase64String($data); Milliseconds = [int]$sw.ElapsedMilliseconds; Error = $null }
        }
        catch {
            $msg = $_.Exception.Message
            if ($_.Exception.InnerException) { $msg = $_.Exception.InnerException.Message }
            [pscustomobject]@{ Port = $port; Response = $null; Milliseconds = $null; Error = $msg }
        }
        finally { $udp.Close() }
    }
}

# CPU and memory use of running containers right now (docker stats, one sample). One line of
# JSON per container; the caller reads the values ("12.34%", "512MiB / 7.6GiB").
$script:HostScript.ContainerStats = {
    param([string[]]$Names)
    if (-not $Names -or $Names.Count -eq 0) { return }
    $out = & docker stats --no-stream --format '{{json .}}' @Names 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker stats mislukt: $(($out | Out-String).Trim())" }
    $out | ForEach-Object { "$_" } | Where-Object { $_.StartsWith('{') }
}

# --- Updates --------------------------------------------------------------------
# Image id (sha256:...) the container was created from; $null when the container does not exist.
$script:HostScript.ContainerImage = {
    param([string]$Container)
    $id = & docker inspect -f '{{.Image}}' $Container 2>&1
    if ($LASTEXITCODE -ne 0) { return $null }
    "$id".Trim()
}

# --- Profile test --------------------------------------------------------------
# Starts a game image in a throwaway container (no published ports, anonymous volume) and
# waits until the ready line appears, the container exits, or the timeout passes. Always
# removes the container. Returns the last log lines so the user can pick the right ready line.
# Spec: ContainerName, Image, Environment, Entrypoint, Command.
$script:HostScript.ProfileTest = {
    param($Spec, [string]$ReadyPattern, [int]$TimeoutSeconds)
    $name = $Spec.ContainerName
    & docker rm -f -v $name 2>&1 | Out-Null
    $pull = & docker pull $Spec.Image 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker pull $($Spec.Image) mislukt: $(($pull | Out-String).Trim())" }

    $a = @('run', '-d', '--name', $name, '--label', 'gsm.profiletest=true')
    foreach ($k in $Spec.Environment.Keys) { $a += @('-e', ($k + '=' + $Spec.Environment[$k])) }
    if ($Spec.Entrypoint) { $a += @('--entrypoint', $Spec.Entrypoint) }
    $a += $Spec.Image
    if ($Spec.Command) { $a += @($Spec.Command) }
    $out = & docker @a 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Testcontainer starten mislukt: $(($out | Out-String).Trim())" }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $result = 'Timeout'
    $exitCode = $null
    $logs = ''
    try {
        while ($sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
            Start-Sleep -Seconds 3
            $logs = & docker logs $name 2>&1 | Out-String
            if ([regex]::IsMatch($logs, $ReadyPattern)) { $result = 'Ready'; break }
            $running = & docker inspect -f '{{.State.Running}}' $name 2>&1
            if ("$running".Trim() -ne 'true') {
                $result = 'Exited'
                $exitCode = [int]("$(& docker inspect -f '{{.State.ExitCode}}' $name 2>&1)".Trim())
                $logs = & docker logs $name 2>&1 | Out-String
                if ([regex]::IsMatch($logs, $ReadyPattern)) { $result = 'Ready' }
                break
            }
        }
    }
    finally { & docker rm -f -v $name 2>&1 | Out-Null }

    # Strip terminal colour codes so the user sees (and can copy) the plain text.
    $esc = [char]27
    $lines = @($logs -split "`r?`n" | ForEach-Object { ("$_" -replace "$esc\[[0-9;?]*[A-Za-z]", '').TrimEnd() } | Where-Object { $_ })
    [pscustomobject]@{ Result = $result; Seconds = [int]$sw.Elapsed.TotalSeconds; ExitCode = $exitCode; LogTail = @($lines | Select-Object -Last 30) }
}

# The value of one environment variable of a container ($null when it has none or does not exist).
$script:HostScript.ContainerEnv = {
    param([string]$Container, [string]$Name)
    $lines = & docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' $Container 2>&1
    if ($LASTEXITCODE -ne 0) { return $null }
    foreach ($l in $lines) { if ("$l".StartsWith($Name + '=')) { return "$l".Substring($Name.Length + 1) } }
    $null
}

# Pulls the newest version of an image and returns its id. An image that cannot be pulled but
# exists on the host (built locally, or no internet) keeps its current id.
$script:HostScript.PullImage = {
    param([string]$Image)
    $pull = & docker pull $Image 2>&1
    $pulled = ($LASTEXITCODE -eq 0)
    $id = & docker image inspect -f '{{.Id}}' $Image 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker pull $Image mislukt: $(($pull | Out-String).Trim())" }
    [pscustomobject]@{ Id = "$id".Trim(); Pulled = $pulled }
}

# Gives an image (by id) a second name, so it stays on the host for a rollback.
$script:HostScript.TagImage = {
    param([string]$Source, [string]$Target)
    $out = & docker tag $Source $Target 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker tag mislukt: $(($out | Out-String).Trim())" }
}

# --- Back-ups to another host -------------------------------------------------------
# A back-up travels in chunks through the control node (base64 text over Remoting): the hosts
# need nothing but Docker, and do not have to reach each other. The receiving host checks the
# SHA-256 before the file gets its real name.

# "<size in bytes> <sha256>" of a back-up file; exit 4 = not found.
$script:HostScript.BackupInfo = {
    param([string]$BackupVolume, [string]$Server, [string]$FileName, [string]$HelperImage)
    $sh = 'f=/backups/$S/$F; [ -f $f ] || exit 4; set -- $(sha256sum $f); echo $(stat -c %s $f) $1'
    $out = & docker run --rm -v ($BackupVolume + ':/backups:ro') -e ('S=' + $Server) -e ('F=' + $FileName) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -eq 4) { throw "Back-up '$FileName' niet gevonden op deze host." }
    if ($LASTEXITCODE -ne 0) { throw "Back-up lezen mislukt: $(($out | Out-String).Trim())" }
    $size, $hash = "$(@($out)[-1])".Trim() -split ' ', 2
    [pscustomobject]@{ SizeBytes = [long]$size; Sha256 = $hash }
}

# One chunk (Index, ChunkMB mebibytes) of a back-up file, as base64 text.
$script:HostScript.BackupReadChunk = {
    param([string]$BackupVolume, [string]$Server, [string]$FileName, [int]$Index, [int]$ChunkMB, [string]$HelperImage)
    $sh = 'dd if=/backups/$S/$F bs=1048576 skip=$SKIP count=$COUNT 2>/dev/null | base64 -w 0'
    $out = & docker run --rm -v ($BackupVolume + ':/backups:ro') -e ('S=' + $Server) -e ('F=' + $FileName) `
        -e ('SKIP=' + ($Index * $ChunkMB)) -e ('COUNT=' + $ChunkMB) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Back-up lezen mislukt: $(($out | Out-String).Trim())" }
    ($out | ForEach-Object { "$_" }) -join ''
}

# Appends a base64 chunk to <file>.part (First = start a new file). The chunk goes in through
# stdin, because it is far too big for a command-line argument.
$script:HostScript.BackupWriteChunk = {
    param([string]$BackupVolume, [string]$Server, [string]$FileName, [string]$Data, [bool]$First, [string]$HelperImage)
    $firstFlag = '0'
    if ($First) { $firstFlag = '1' }
    $sh = 'mkdir -p /backups/$S && if [ $FIRST = 1 ]; then : > /backups/$S/$F.part; fi; tr -d \\r\\n | base64 -d >> /backups/$S/$F.part'
    $out = $Data | & docker run -i --rm -v ($BackupVolume + ':/backups') -e ('S=' + $Server) -e ('F=' + $FileName) -e ('FIRST=' + $firstFlag) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Back-up schrijven mislukt: $(($out | Out-String).Trim())" }
}

# Gives <file>.part its real name when its SHA-256 matches; otherwise removes it (exit 5).
$script:HostScript.BackupCommit = {
    param([string]$BackupVolume, [string]$Server, [string]$FileName, [string]$Sha256, [string]$HelperImage)
    $sh = 'p=/backups/$S/$F.part; [ -f $p ] || exit 4; set -- $(sha256sum $p); if [ $1 != $H ]; then rm -f $p; exit 5; fi; mv $p /backups/$S/$F'
    $out = & docker run --rm -v ($BackupVolume + ':/backups') -e ('S=' + $Server) -e ('F=' + $FileName) -e ('H=' + $Sha256) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -eq 5) { throw 'De kopie is beschadigd (controlegetal klopt niet) en is verwijderd.' }
    if ($LASTEXITCODE -ne 0) { throw "Back-up afronden mislukt: $(($out | Out-String).Trim())" }
}

# --- Update checks -------------------------------------------------------------------

# The image a container uses: its id, then its registry digests ("repo@sha256:..."). With the
# containerd image store the id is the registry digest itself, also when the tag moved on.
$script:HostScript.ImageDigests = {
    param([string]$Container)
    $id = & docker inspect -f '{{.Image}}' $Container 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $id) { return }
    $id = "$id".Trim()
    $id
    $json = & docker image inspect -f '{{json .RepoDigests}}' $id 2>$null
    if ($LASTEXITCODE -eq 0 -and $json) { @("$json" | ConvertFrom-Json) }
}

# The lines of a Steam app's manifest in a server's volume (installed build, target build, state).
$script:HostScript.SteamManifest = {
    param([string]$Volume, [string]$AppId, [string]$HelperImage)
    $sh = 'f=/data/steamapps/appmanifest_$A.acf; [ -f $f ] || exit 4; cat $f'
    $out = & docker run --rm -v ($Volume + ':/data:ro') -e ('A=' + $AppId) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -eq 4) { return }
    if ($LASTEXITCODE -ne 0) { throw "Steam-manifest lezen mislukt: $(($out | Out-String).Trim())" }
    $out | ForEach-Object { "$_" }
}

# The newest public build of a Steam app, asked with SteamCMD inside the running container.
$script:HostScript.SteamLatestBuild = {
    param([string]$Container, [string]$SteamCmd, [string]$User, [string]$AppId)
    $a = @('exec')
    if ($User) { $a += @('-u', $User) }
    $a += @($Container, $SteamCmd, '+login', 'anonymous', '+app_info_update', '1', '+app_info_print', $AppId, '+quit')
    $out = & docker @a 2>&1
    $text = ($out | ForEach-Object { "$_" }) -join "`n"
    # \x22 is a double quote: "branches" { "public" { "buildid" "123" ...
    $m = [regex]::Match($text, '\x22branches\x22\s*\{\s*\x22public\x22\s*\{\s*\x22buildid\x22\s*\x22(\d+)\x22')
    if ($m.Success) { $m.Groups[1].Value }
}

# Before a Steam game update: put the manifest of the installed build aside and remove a stuck
# download. Steam refuses anonymous logins the manifest of an old build ("Access Denied", state
# 0x6); without it, SteamCMD checks the files against the newest build and downloads what changed.
$script:HostScript.SteamPrepareUpdate = {
    param([string]$Volume, [string]$AppId, [string]$HelperImage)
    $sh = 'cd /data/steamapps 2>/dev/null || exit 0; if [ -f appmanifest_$A.acf ]; then mv -f appmanifest_$A.acf appmanifest_$A.acf.old; fi; rm -rf downloading/$A temp/$A'
    $out = & docker run --rm -v ($Volume + ':/data') -e ('A=' + $AppId) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Steam-update voorbereiden mislukt: $(($out | Out-String).Trim())" }
}
