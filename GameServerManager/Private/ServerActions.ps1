function Get-GsmUsedPort {
    <#
    .SYNOPSIS
        The ports that are taken on a host ("tcp/25565"): bound there now, or reserved by one of
        our servers on it (also stopped ones).
    #>
    param([Parameter(Mandatory)]$GsmHost)
    $used = [System.Collections.Generic.List[string]]::new()
    foreach ($p in @(Invoke-GsmOnSingleHost -GsmHost $GsmHost -ScriptBlock $script:HostScript.UsedPorts)) { $used.Add($p) }
    foreach ($other in @(Get-GsmServerRecord | Where-Object Host -eq $GsmHost.Name)) {
        foreach ($p in @($other.Ports)) { $used.Add("$($p.Protocol)/$($p.HostPort)") }
    }
    , $used
}

function Get-GsmJavaHeap {
    <#
    .SYNOPSIS
        Heap sizes for a Java server under a memory limit: the heap may grow to the limit minus room
        for Java itself (a quarter, at least 512 MB and at most 1.5 GB), and starts small.
    .EXAMPLE
        Get-GsmJavaHeap -MemoryGB 4    # MaxMB 3072, InitMB 1024
    #>
    param([Parameter(Mandatory)][ValidateRange(1, 1024)][int]$MemoryGB)
    $total = $MemoryGB * 1024
    $room = [int][math]::Min(1536, [math]::Max(512, [math]::Round($total / 4)))
    $max = [int][math]::Max(512, $total - $room)
    [pscustomobject]@{ MaxMB = $max; InitMB = [int][math]::Min(1024, [math]::Floor($max / 2)); LimitMB = $total }
}

function Get-GsmImageTag {
    # The server's own tags for its image: 'current' (in use) and 'previous' (to roll back to).
    param([Parameter(Mandatory)][string]$Name, [ValidateSet('current', 'previous')][string]$Which = 'current')
    "gsm-image/$($Name):$Which"
}

function New-GsmContainerSpec {
    <#
    .SYNOPSIS
        What the container of a server looks like (image, volume, ports, environment, labels),
        from its game profile. Used when a server is created and again when it is updated or moved.
    #>
    # Only builds a hashtable; creating the container is done (with ShouldProcess) by the callers.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    # The game reads the join password as plain text from its environment; it comes from the server file.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'Password')]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)]$GameProfile,
        [object[]]$Ports = @(),
        [int]$MemoryGB,
        [string]$Password,
        # Another image than the profile's, e.g. the previous version when an update is rolled back.
        [string]$Image,
        # Do not pull the image first (a local image such as the rollback copy).
        [switch]$NoPull
    )
    $environment = @{}
    $envDefaults = Get-GsmOptional $GameProfile 'Environment'
    if ($envDefaults) {
        foreach ($k in $envDefaults.Keys) { $environment[$k] = Expand-GsmProfileValue -Value ([string]$envDefaults[$k]) -ServerName $Name }
    }
    # MemoryGB is the most the server may use. Java games (JavaHeap) start with a small heap that
    # grows when needed, up to what fits under the limit; older profiles give a fixed size (MemoryEnv).
    $javaHeap = Get-GsmOptional $GameProfile 'JavaHeap'
    $memoryEnv = Get-GsmOptional $GameProfile 'MemoryEnv'
    if ($javaHeap -and $MemoryGB) {
        $heap = Get-GsmJavaHeap -MemoryGB $MemoryGB
        $environment[$javaHeap.MaxEnv] = "$($heap.MaxMB)M"
        if (Get-GsmOptional $javaHeap 'InitEnv') { $environment[$javaHeap.InitEnv] = "$($heap.InitMB)M" }
    }
    elseif ($memoryEnv -and $MemoryGB) { $environment[$memoryEnv.Name] = $memoryEnv.Format -f $MemoryGB }
    $passwordEnv = Get-GsmOptional $GameProfile 'PasswordEnv'
    if ($Password -and $passwordEnv) { $environment[$passwordEnv] = $Password }
    $command = Get-GsmOptional $GameProfile 'Command'
    @{
        ContainerName = Get-GsmContainerName $Name
        Image         = if ($Image) { $Image } else { $GameProfile.Image }
        Pull          = -not $NoPull
        Volume        = Get-GsmVolumeName $Name
        DataPath      = $GameProfile.DataPath
        Interactive   = [bool](Get-GsmOptional $GameProfile 'Interactive')
        Ports         = @($Ports | ForEach-Object { "$($_.HostPort):$($_.ContainerPort)/$($_.Protocol)" })
        Environment   = $environment
        MemoryLimitMB = if ($MemoryGB) { $MemoryGB * 1024 } else { 0 }
        Labels        = @{ 'gsm.managed' = 'true'; 'gsm.server' = $Name; 'gsm.game' = $GameProfile.Id }
        KeepAs        = Get-GsmImageTag -Name $Name -Which current
        Entrypoint    = Get-GsmOptional $GameProfile 'Entrypoint'
        Command       = if ($command) { [string[]]@($command) } else { $null }
    }
}

function Invoke-GsmServerAction {
    <#
    .SYNOPSIS
        Shared implementation of Start/Stop: groups servers per host and runs all hosts in parallel.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Name,
        [Parameter(Mandatory)][ValidateSet('Start', 'Stop')][string]$Action,
        [string]$StartedBy = 'user'
    )
    $settings = Get-GsmSetting
    $records = foreach ($n in $Name) {
        $rec = Get-GsmServerRecord -Name $n
        if (-not $rec) { throw "Onbekende server '$n'." }
        $rec
    }

    # A server that is still starting ignores the stop signal and gets killed after the
    # timeout (exit code 137), so let it finish starting first.
    if ($Action -eq 'Stop') {
        foreach ($rec in $records) {
            Wait-GsmServerReady -Record $rec -TimeoutSeconds $settings.StopWaitForReadySeconds
            Invoke-GsmStopCommand -Record $rec -TimeoutSeconds $settings.StopTimeoutSeconds
        }
    }

    $byHost = $records | Group-Object Host
    $hosts = @(Get-GsmHost -Name @($byHost.Name))
    $argumentMap = @{}
    foreach ($g in $byHost) {
        $containers = [string[]]@($g.Group.Container)
        $argumentMap[$g.Name] = if ($Action -eq 'Start') { @(, $containers) } else { @($containers, $settings.StopTimeoutSeconds) }
    }
    $sb = if ($Action -eq 'Start') { $script:HostScript.StartContainer } else { $script:HostScript.StopContainer }

    $failures = [System.Collections.Generic.List[string]]::new()
    foreach ($r in Invoke-GsmOnHost -GsmHost $hosts -ScriptBlock $sb -ArgumentMap $argumentMap) {
        $group = $byHost | Where-Object Name -eq $r.Host
        foreach ($rec in $group.Group) {
            if ($r.Success) {
                $rec.DesiredState = if ($Action -eq 'Start') { 'Running' } else { 'Stopped' }
                if ($Action -eq 'Start') { $rec.LastStartedBy = $StartedBy }
                if ($Action -eq 'Start' -and $StartedBy -eq 'user') {
                    # A manual start clears the crash history.
                    $rec.RestartAttempts = @(); $rec.LastRecoveredAt = $null; $rec.RecoveryFailed = $false
                }
                Save-GsmServerRecord -Record $rec
                Write-GsmLog -Message "Server '$($rec.Name)': $Action gelukt" -HostName $r.Host -Server $rec.Name -Action "${Action}Server" -Result 'Success'
            }
            else {
                $failures.Add("$($rec.Name) ($($r.Host)): $($r.Error)")
                Write-GsmLog -Level ERROR -Message "Server '$($rec.Name)': $Action mislukt: $($r.Error)" -HostName $r.Host -Server $rec.Name -Action "${Action}Server" -Result 'Failed'
            }
        }
    }
    if ($failures.Count) {
        Write-Error -Message ("$Action mislukt voor: " + ($failures -join '; '))
    }
}

function Wait-GsmServerReady {
    <#
    .SYNOPSIS
        Waits until a running server shows its ready line (or stops running, or the timeout passes).
    #>
    param([Parameter(Mandatory)]$Record, [int]$TimeoutSeconds = 120, [int]$PollSeconds = 3)
    $gameProfile = Get-GameProfile -Id $Record.Game
    $gsmHost = Get-GsmHost -Name $Record.Host
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $logged = $false
    while ($true) {
        $h = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Health -ArgumentList $Record.Container, $gameProfile.ReadyPattern
        if (-not $h.Running -or $h.Ready) { return }
        if ($sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            Write-GsmLog -Level WARNING -Message "Server '$($Record.Name)' nog niet klaar na $TimeoutSeconds s; toch stoppen" -HostName $Record.Host -Server $Record.Name -Action 'StopServer' -Result 'Timeout'
            return
        }
        if (-not $logged) {
            Write-GsmLog -Message "Server '$($Record.Name)' is nog aan het opstarten; wacht tot hij klaar is voor het stoppen" -HostName $Record.Host -Server $Record.Name -Action 'StopServer' -Result 'Waiting'
            $logged = $true
        }
        Start-Sleep -Seconds $PollSeconds
    }
}

function Invoke-GsmStopCommand {
    <#
    .SYNOPSIS
        For games whose profile has a StopCommand (Unturned: 'shutdown'): ask the server to
        save and quit by itself and wait until the container exited. docker stop follows anyway.
    #>
    param([Parameter(Mandatory)]$Record, [int]$TimeoutSeconds = 60, [int]$PollSeconds = 2)
    $gameProfile = Get-GameProfile -Id $Record.Game
    if (-not $gameProfile.PSObject.Properties['StopCommand'] -or -not $gameProfile.StopCommand) { return }
    $gsmHost = Get-GsmHost -Name $Record.Host
    $h = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Health -ArgumentList $Record.Container, $gameProfile.ReadyPattern
    if (-not $h.Running) { return }
    try {
        Invoke-GsmConsoleCommand -Record $Record -GameProfile $gameProfile -Command $gameProfile.StopCommand | Out-Null
    }
    catch {
        Write-GsmLog -Level WARNING -Message "Stopcommando naar '$($Record.Name)' mislukt, gewone stop: $($_.Exception.Message)" -HostName $Record.Host -Server $Record.Name -Action 'StopServer' -Result 'Failed'
        return
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        Start-Sleep -Seconds $PollSeconds
        $h = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Health -ArgumentList $Record.Container, $gameProfile.ReadyPattern
        if (-not $h.Running) { return }
    }
    Write-GsmLog -Level WARNING -Message "Server '$($Record.Name)' niet afgesloten na '$($gameProfile.StopCommand)' binnen $TimeoutSeconds s; docker stop" -HostName $Record.Host -Server $Record.Name -Action 'StopServer' -Result 'Timeout'
}

function Reset-GsmServerContainer {
    <#
    .SYNOPSIS
        Replaces a server's container by a new one from the given image, with the same name,
        ports and settings. The world volume is kept.
    #>
    # Internal: Update-GameServer and Move-GameServer already ask (ShouldProcess) before calling it.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile, [Parameter(Mandatory)][string]$Image, [switch]$NoPull)
    $gsmHost = Get-GsmHost -Name $Record.Host
    $spec = New-GsmContainerSpec -Name $Record.Name -GameProfile $GameProfile -Ports @($Record.Ports) -MemoryGB ([int](Get-GsmOptional $Record 'MemoryGB')) -Password (Get-GsmOptional $Record 'Password') -Image $Image -NoPull:$NoPull
    Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.RemoveContainer -ArgumentList $Record.Container, $Record.Volume, $false | Out-Null
    $id = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.CreateContainer -ArgumentList @(, $spec)
    $fresh = Get-GsmServerRecord -Name $Record.Name
    $fresh | Add-Member -NotePropertyName ContainerId -NotePropertyValue $id -Force
    # A new container starts a new history: forget the ready state of the old one.
    $fresh.ReadyForStart = $null
    Save-GsmServerRecord -Record $fresh
}

function Wait-GsmServerHealthy {
    <#
    .SYNOPSIS
        After a start: $true once the ready line appears, $false when the container stops
        (crash) or the timeout passes.
    #>
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile, [int]$TimeoutSeconds = 300, [int]$PollSeconds = 3)
    $gsmHost = Get-GsmHost -Name $Record.Host
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $h = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Health -ArgumentList $Record.Container, $GameProfile.ReadyPattern
        if ($h.Ready) { return $true }
        if (-not $h.Running) { return $false }
        if ($sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) { return $false }
        Start-Sleep -Seconds $PollSeconds
    }
}
