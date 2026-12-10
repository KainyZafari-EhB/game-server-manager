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
        Heap sizes for a Java server: it starts small (half the maximum, at most 1 GB) and may grow
        to MemoryGB when it needs to.
    .EXAMPLE
        Get-GsmJavaHeap -MemoryGB 4    # MaxMB 4096, InitMB 1024
    #>
    param([Parameter(Mandatory)][ValidateRange(1, 1024)][int]$MemoryGB)
    $max = $MemoryGB * 1024
    [pscustomobject]@{ MaxMB = $max; InitMB = [int][math]::Min(1024, [math]::Floor($max / 2)) }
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
    # Java games (JavaHeap) start with a small heap that grows when needed, up to MemoryGB, and give
    # memory back when it is quiet; older profiles give a fixed size (MemoryEnv). There is no Docker
    # memory limit: a container that reaches one is killed, which is worse than a busy server.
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

    if ($Action -eq 'Stop') {
        # Record the wish first, so the monitor never mistakes a server that is shutting down
        # for a crash and starts it again.
        $now = (Get-Date).ToString('o')
        foreach ($rec in $records | Where-Object { $StartedBy -ne 'monitor' }) {
            $null = Update-GsmServerRecord -Name $rec.Name -Property @{ DesiredState = 'Stopped'; DesiredStateChangedAt = $now }
        }
        # A server that is still starting ignores the stop signal and gets killed after the
        # timeout (exit code 137), so let it finish starting first. Both waits cover all
        # servers at once: the total wait is the slowest server, not the sum.
        Wait-GsmServerReady -Record $records -TimeoutSeconds $settings.StopWaitForReadySeconds
        Invoke-GsmStopCommand -Record $records -TimeoutSeconds $settings.StopTimeoutSeconds
    }
    elseif ($StartedBy -eq 'monitor') {
        # The user may have stopped or removed a server since the monitor decided to restart it.
        $records = @($records | ForEach-Object { Get-GsmServerRecord -Name $_.Name } | Where-Object { $_ -and $_.DesiredState -eq 'Running' })
        if (-not $records) { return }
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
                if ($Action -eq 'Start') {
                    # Only these fields: the record may have changed on disk since it was read.
                    $change = @{ DesiredState = 'Running'; LastStartedBy = $StartedBy }
                    if ($StartedBy -eq 'user') {
                        # A manual start clears the crash history.
                        $change += @{ RestartAttempts = @(); LastRecoveredAt = $null; RecoveryFailed = $false; DesiredStateChangedAt = (Get-Date).ToString('o') }
                    }
                    $null = Update-GsmServerRecord -Name $rec.Name -Property $change
                }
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

function Get-GsmServerHealth {
    # Health of one server (running? ready line seen?) on its host.
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile)
    Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $Record.Host) -ScriptBlock $script:HostScript.Health -ArgumentList $Record.Container, $GameProfile.ReadyPattern
}

function Wait-GsmServerReady {
    <#
    .SYNOPSIS
        Waits until every running server shows its ready line (or stops running, or the timeout passes).
        All servers are polled in the same loop, so they are waited for at the same time.
    #>
    param([Parameter(Mandatory)][object[]]$Record, [int]$TimeoutSeconds = 120, [int]$PollSeconds = 3)
    $pending = [System.Collections.Generic.List[object]]::new()
    foreach ($rec in $Record) { $pending.Add($rec) }
    $logged = @{}
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        foreach ($rec in @($pending)) {
            $h = Get-GsmServerHealth -Record $rec -GameProfile (Get-GameProfile -Id $rec.Game)
            if (-not $h.Running -or $h.Ready) { $null = $pending.Remove($rec); continue }
            if (-not $logged.ContainsKey($rec.Name)) {
                Write-GsmLog -Message "Server '$($rec.Name)' is nog aan het opstarten; wacht tot hij klaar is voor het stoppen" -HostName $rec.Host -Server $rec.Name -Action 'StopServer' -Result 'Waiting'
                $logged[$rec.Name] = $true
            }
        }
        if (-not $pending.Count) { return }
        if ($sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            foreach ($rec in $pending) {
                Write-GsmLog -Level WARNING -Message "Server '$($rec.Name)' nog niet klaar na $TimeoutSeconds s; toch stoppen" -HostName $rec.Host -Server $rec.Name -Action 'StopServer' -Result 'Timeout'
            }
            return
        }
        Start-Sleep -Seconds $PollSeconds
    }
}

function Invoke-GsmStopCommand {
    <#
    .SYNOPSIS
        For games whose profile has a StopCommand (Unturned: 'shutdown'): ask each server to
        save and quit by itself and wait until the containers exited. docker stop follows anyway.
    #>
    param([Parameter(Mandatory)][object[]]$Record, [int]$TimeoutSeconds = 60, [int]$PollSeconds = 2)
    $waiting = [System.Collections.Generic.List[object]]::new()
    foreach ($rec in $Record) {
        $gameProfile = Get-GameProfile -Id $rec.Game
        if (-not $gameProfile.PSObject.Properties['StopCommand'] -or -not $gameProfile.StopCommand) { continue }
        if (-not (Get-GsmServerHealth -Record $rec -GameProfile $gameProfile).Running) { continue }
        try {
            Invoke-GsmConsoleCommand -Record $rec -GameProfile $gameProfile -Command $gameProfile.StopCommand | Out-Null
            $waiting.Add([pscustomobject]@{ Record = $rec; Profile = $gameProfile })
        }
        catch {
            Write-GsmLog -Level WARNING -Message "Stopcommando naar '$($rec.Name)' mislukt, gewone stop: $($_.Exception.Message)" -HostName $rec.Host -Server $rec.Name -Action 'StopServer' -Result 'Failed'
        }
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($waiting.Count -and $sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        Start-Sleep -Seconds $PollSeconds
        foreach ($w in @($waiting)) {
            if (-not (Get-GsmServerHealth -Record $w.Record -GameProfile $w.Profile).Running) { $null = $waiting.Remove($w) }
        }
    }
    foreach ($w in $waiting) {
        Write-GsmLog -Level WARNING -Message "Server '$($w.Record.Name)' niet afgesloten na '$($w.Profile.StopCommand)' binnen $TimeoutSeconds s; docker stop" -HostName $w.Record.Host -Server $w.Record.Name -Action 'StopServer' -Result 'Timeout'
    }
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
    # Read the password before the old container (which holds it) is removed.
    $password = Get-GsmServerPassword -Record $Record -GameProfile $GameProfile
    $spec = New-GsmContainerSpec -Name $Record.Name -GameProfile $GameProfile -Ports @($Record.Ports) -MemoryGB ([int](Get-GsmOptional $Record 'MemoryGB')) -Password $password -Image $Image -NoPull:$NoPull
    Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.RemoveContainer -ArgumentList $Record.Container, $Record.Volume, $false | Out-Null
    $id = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.CreateContainer -ArgumentList @(, $spec)
    # A new container starts a new history: forget the ready state of the old one.
    $null = Update-GsmServerRecord -Name $Record.Name -Property @{ ContainerId = $id; ReadyForStart = $null }
}

function Get-GsmServerPassword {
    <#
    .SYNOPSIS
        The join password of a server whose game reads it from the environment (PasswordEnv),
        to make its container again. It is not kept in the server file: it is read from the
        current container. $null for games that keep it in their own config file (it stays in the volume).
    #>
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile)
    $envName = Get-GsmOptional $GameProfile 'PasswordEnv'
    if (-not $envName) { return $null }
    $legacy = Get-GsmOptional $Record 'Password'   # server files from older versions
    if ($legacy) { return $legacy }
    Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $Record.Host) -ScriptBlock $script:HostScript.ContainerEnv -ArgumentList $Record.Container, $envName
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
