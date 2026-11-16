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
        # ss -H -tuln: "tcp LISTEN 0 4096 0.0.0.0:25565 0.0.0.0:*"
        foreach ($line in (& ss -H -tuln 2>$null)) {
            $parts = $line -split '\s+'
            if ($parts.Count -lt 5) { continue }
            $port = ($parts[4] -split ':')[-1]
            if ($port -match '^\d+$') { $used.Add("$($parts[0])/$port") }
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
#       Environment (hashtable), Labels (hashtable), Interactive (bool)
$script:HostScript.CreateContainer = {
    param($Spec)
    $pull = & docker pull $Spec.Image 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker pull $($Spec.Image) mislukt: $($pull | Out-String)" }

    $a = @('create', '--name', $Spec.ContainerName, '--restart', 'no',
        '-v', ($Spec.Volume + ':' + $Spec.DataPath))
    if ($Spec.Interactive) { $a += @('-i', '-t') }
    foreach ($p in $Spec.Ports) { $a += @('-p', $p) }
    foreach ($k in $Spec.Environment.Keys) { $a += @('-e', ($k + '=' + $Spec.Environment[$k])) }
    foreach ($k in $Spec.Labels.Keys) { $a += @('--label', ($k + '=' + $Spec.Labels[$k])) }
    $a += $Spec.Image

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

# Runs a console command inside the container, e.g. docker exec gsm-x rcon-cli save-all
$script:HostScript.ExecCommand = {
    param([string]$Container, [string[]]$Prefix, [string]$Command)
    $out = & docker exec $Container @Prefix $Command 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Commando '$Command' mislukt: $(($out | Out-String).Trim())" }
    ($out | Out-String).Trim()
}
