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
        $diskPath = $env:SystemDrive + '\'
    }
    else {
        $line = Get-Content '/proc/meminfo' | Where-Object { $_ -like 'MemAvailable:*' }
        $freeMemBytes = [double](($line -split '\s+')[1]) * 1KB
        $diskPath = '/'
        $root = & docker info --format '{{.DockerRootDir}}' 2>$null
        if ($LASTEXITCODE -eq 0 -and $root -and (Test-Path "$root".Trim())) { $diskPath = "$root".Trim() }
    }
    $drive = New-Object System.IO.DriveInfo -ArgumentList $diskPath
    [pscustomobject]@{
        FreeMemoryGB = [math]::Round($freeMemBytes / 1GB, 1)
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
#       Entrypoint (string, optional), Command (string[], optional), MemoryLimitGB (int, optional)
$script:HostScript.CreateContainer = {
    param($Spec)
    $pull = & docker pull $Spec.Image 2>&1
    if ($LASTEXITCODE -ne 0) {
        # No internet or a Docker Hub rate limit: an image that is already here is good enough.
        & docker image inspect $Spec.Image *> $null
        if ($LASTEXITCODE -ne 0) { throw "docker pull $($Spec.Image) mislukt: $($pull | Out-String)" }
        Write-Warning "docker pull $($Spec.Image) mislukt; de image die al op de host staat wordt gebruikt."
    }

    $a = @('create', '--name', $Spec.ContainerName, '--restart', 'no',
        '-v', ($Spec.Volume + ':' + $Spec.DataPath))
    # Keep stdin open (no TTY) so console commands can be piped in with docker attach.
    if ($Spec.Interactive) { $a += '-i' }
    if ($Spec.MemoryLimitGB) { $a += @('--memory', ([string][int]$Spec.MemoryLimitGB + 'g')) }
    foreach ($p in $Spec.Ports) { $a += @('-p', $p) }
    foreach ($k in $Spec.Environment.Keys) { $a += @('-e', ($k + '=' + $Spec.Environment[$k])) }
    foreach ($k in $Spec.Labels.Keys) { $a += @('--label', ($k + '=' + $Spec.Labels[$k])) }
    if ($Spec.Entrypoint) { $a += @('--entrypoint', $Spec.Entrypoint) }
    $a += $Spec.Image
    if ($Spec.Command) { $a += @($Spec.Command) }

    $out = & docker @a 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker create mislukt: $($out | Out-String)" }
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

$script:HostScript.RemoveContainer = {
    param([string]$Name, [string]$Volume, [bool]$RemoveVolume)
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
        $logs = & docker logs --since $state.StartedAt $Name 2>&1 | Out-String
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
    # Strip terminal colour/control codes (ESC[..m, ESC[6n) and carriage returns.
    $esc = [char]27
    $logs = & docker logs --since $since $Container 2>&1 | ForEach-Object { ("$_" -replace "$esc\[[0-9;?]*[A-Za-z]", '').TrimEnd() }
    ($logs | Where-Object { $_ -and $_ -notmatch 'Shader|subshaders' }) -join [Environment]::NewLine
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
    $sh = 'set -f; [ -f /data/$P ] || exit 0; grep -v ^$K /data/$P > /tmp/c; cat /tmp/c > /data/$P'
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
    $sh = 'set -f; mkdir -p /data/$(dirname $P) && touch /data/$P && grep -v ^$K /data/$P > /tmp/c; echo $K $V >> /tmp/c && cat /tmp/c > /data/$P && chmod 666 /data/$P'
    $out = & docker run --rm -v ($Volume + ':/data') -e ('P=' + $Path) -e ('K=' + $Key) -e ('V=' + $Value) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Configuratie schrijven mislukt: $(($out | Out-String).Trim())" }
}

# Creates an empty file in the data volume (e.g. the flag that lets the game update on its next start).
$script:HostScript.TouchFile = {
    param([string]$Volume, [string]$Path, [string]$HelperImage)
    $out = & docker run --rm -v ($Volume + ':/data') -e ('P=' + $Path) $HelperImage sh -c 'set -f; touch /data/$P && chmod 666 /data/$P' 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Bestand in de data aanmaken mislukt: $(($out | Out-String).Trim())" }
}

# Reads small files from the data volume (read-only). Returns a hashtable path -> content
# ($null when the file does not exist), e.g. the whitelist, also while the server is stopped.
$script:HostScript.ReadDataFile = {
    param([string]$Volume, [string[]]$Paths, [string]$HelperImage)
    $sh = 'set -f; for p in $PATHS; do echo "==GSM-FILE== $p"; if [ -f /data/$p ]; then cat /data/$p; echo; else echo ==GSM-MISSING==; fi; done'
    $out = & docker run --rm -v ($Volume + ':/data:ro') -e ('PATHS=' + ($Paths -join ' ')) $HelperImage sh -c $sh 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Bestanden lezen mislukt: $(($out | Out-String).Trim())" }
    $result = @{}
    $current = $null
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($line in @($out) + '==GSM-FILE== ') {
        $text = "$line"
        if ($text.StartsWith('==GSM-FILE== ')) {
            if ($current) {
                if ($lines.Count -eq 1 -and $lines[0] -eq '==GSM-MISSING==') { $result[$current] = $null }
                else { $result[$current] = ($lines -join "`n").Trim() }
            }
            $current = $text.Substring(13)
            $lines.Clear()
        }
        else { $lines.Add($text) }
    }
    $result
}
