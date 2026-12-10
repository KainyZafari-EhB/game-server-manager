function Move-GameServer {
    <#
    .SYNOPSIS
        Moves a game server, with its world, to another host.
    .DESCRIPTION
        1. Checks the destination first: enough RAM/CPU/disk, free ports (the same port numbers
           when they are free there, otherwise the next free ones), no world of this name yet.
        2. Stops the server and makes a back-up ('pre-move').
        3. Copies the back-up to the destination (checked with SHA-256), creates the container
           there and puts the world in.
        4. Starts it there and waits until it is ready (a stopped server is stopped again).
        5. Only then removes the container and world on the old host. The back-ups stay there.
        If anything in 3 or 4 fails, everything on the destination is removed and the server
        stays (and runs again) on the old host.
        Players have to use the new address and ports afterwards: see Get-GameServerJoinInfo.
    .PARAMETER Port
        Host ports per profile port name on the destination, e.g. @{ game = 25570 }.
    .EXAMPLE
        Move-GameServer survival -DestinationHost pc-jan
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [Parameter(Mandatory)][string]$DestinationHost,
        [hashtable]$Port = @{},
        [ValidateRange(10, 7200)][int]$TimeoutSeconds
    )
    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $from = $rec.Host
        if ($DestinationHost -eq $from) { throw "Server '$Name' staat al op '$DestinationHost'." }
        $source = Get-GsmHost -Name $from
        $target = Get-GsmHost -Name $DestinationHost
        $gameProfile = Get-GameProfile -Id $rec.Game
        $settings = Get-GsmSetting
        $log = @{ HostName = $from; Server = $Name; Action = 'Move' }
        $fail = { param($why) Write-GsmLog -Level WARNING -Message "Server '$Name' niet verplaatst naar '$DestinationHost': $why" @log -Result 'Rejected'; throw "Server '$Name' niet verplaatst naar '$DestinationHost'. $why" }

        # 1. Checks on the destination, before anything changes.
        $required = @{ MemoryGB = [math]::Max([int]$rec.MemoryGB, $gameProfile.MinResources.MemoryGB); CpuCores = $gameProfile.MinResources.CpuCores; DiskGB = $gameProfile.MinResources.DiskGB }
        $check = Test-GsmResourceRequirement -Available (Invoke-GsmOnSingleHost -GsmHost $target -ScriptBlock $script:HostScript.Resources) -Required $required
        if (-not $check.Ok) { & $fail ($check.Problems -join '; ') }
        if (Invoke-GsmOnSingleHost -GsmHost $target -ScriptBlock $script:HostScript.VolumeExists -ArgumentList $rec.Volume) {
            & $fail "Op '$DestinationHost' staat al een wereld '$($rec.Volume)' (van een eerdere server met deze naam); die wordt niet overschreven."
        }
        $used = Get-GsmUsedPort -GsmHost $target
        $same = @{}
        foreach ($p in @($rec.Ports)) { $same[$p.Name] = [int]$p.HostPort }
        foreach ($k in $Port.Keys) { $same[$k] = $Port[$k] }
        try { $ports = Resolve-GsmPortMapping -ProfilePorts $gameProfile.Ports -Requested $same -UsedPorts $used -SearchRange $settings.PortSearchRange }
        catch {
            # The old numbers are taken there: only what was asked for, the rest the next free port.
            try { $ports = Resolve-GsmPortMapping -ProfilePorts $gameProfile.Ports -Requested $Port -UsedPorts $used -SearchRange $settings.PortSearchRange }
            catch { & $fail $_.Exception.Message }
        }
        $portText = ($ports | ForEach-Object { "$($_.Name) $($_.Protocol.ToUpper()) $($_.HostPort)" }) -join ', '
        if (-not $PSCmdlet.ShouldProcess("$Name ($from -> $DestinationHost, $portText)", 'Gameserver verplaatsen')) { return }

        $timeout = if ($TimeoutSeconds) { $TimeoutSeconds } elseif (Get-GsmOptional $gameProfile 'StartupTimeoutSeconds') { [int]$gameProfile.StartupTimeoutSeconds } else { [int]$settings.StartupTimeoutSeconds }
        $wasRunning = (Get-GameServer -Name $Name).Status -in 'Running', 'Recovered', 'Unresponsive'
        $original = $rec | ConvertTo-Json -Depth 10
        Write-GsmLog -Message "Server '$Name' wordt verplaatst van '$from' naar '$DestinationHost' ($portText)" @log -Result 'Started'

        # 2. Stop and back up.
        if ($wasRunning) { Invoke-GsmServerAction -Name $Name -Action Stop -ErrorAction Stop }
        try { $backup = Backup-GameServer -Name $Name -Label 'pre-move' -NoPrune -Confirm:$false }
        catch {
            if ($wasRunning) { Invoke-GsmServerAction -Name $Name -Action Start -ErrorAction Continue }
            throw "Verplaatsen van '$Name' gestopt: de back-up vooraf mislukte ($($_.Exception.Message)). Er is niets veranderd."
        }

        # 3 + 4. Build it on the destination and check that it starts.
        $tags = [string[]]@((Get-GsmImageTag -Name $Name -Which current), (Get-GsmImageTag -Name $Name -Which previous))
        $created = $false
        try {
            Copy-GsmBackupFile -Server $Name -FileName $backup.Name -FromHost $from -ToHost $DestinationHost | Out-Null
            $image = if (Get-GsmOptional $rec 'Image') { $rec.Image } else { $gameProfile.Image }
            $spec = New-GsmContainerSpec -Name $Name -GameProfile $gameProfile -Ports $ports -MemoryGB ([int]$rec.MemoryGB) -Password (Get-GsmServerPassword -Record $rec -GameProfile $gameProfile) -Image $image
            $created = $true
            $id = Invoke-GsmOnSingleHost -GsmHost $target -ScriptBlock $script:HostScript.CreateContainer -ArgumentList @(, $spec)
            Invoke-GsmOnSingleHost -GsmHost $target -ScriptBlock $script:HostScript.BackupRestore `
                -ArgumentList $rec.Volume, $settings.Backup.Volume, $Name, $backup.Name, (Get-GsmBackupPath -GameProfile $gameProfile), $settings.Backup.HelperImage | Out-Null

            $moved = $original | ConvertFrom-Json
            $moved.Host = $DestinationHost
            $moved.Ports = @($ports)
            $moved | Add-Member -NotePropertyName ContainerId -NotePropertyValue $id -Force
            $moved.ReadyForStart = $null
            $moved.RestartAttempts = @()
            $moved.RecoveryFailed = $false
            # A copy of the back-ups on the destination itself does not help any more: the old host
            # takes over that role.
            if ((Get-GsmOptional $moved.Backup 'CopyToHost') -eq $DestinationHost) { $moved.Backup.CopyToHost = $from }
            Set-GsmServerRecord -Record $moved

            Invoke-GsmServerAction -Name $Name -Action Start -ErrorAction Stop
            if (-not (Wait-GsmServerHealthy -Record (Get-GsmServerRecord -Name $Name) -GameProfile $gameProfile -TimeoutSeconds $timeout)) {
                throw "de server werd op '$DestinationHost' niet klaar binnen $timeout s"
            }
            if (-not $wasRunning) { Invoke-GsmServerAction -Name $Name -Action Stop -ErrorAction Continue }
        }
        catch {
            $err = $_.Exception.Message
            if ($created) {
                try { Invoke-GsmOnSingleHost -GsmHost $target -ScriptBlock $script:HostScript.RemoveContainer -ArgumentList (Get-GsmContainerName $Name), $rec.Volume, $true, $tags | Out-Null }
                catch { Write-GsmLog -Level WARNING -Message "Opruimen op '$DestinationHost' mislukt: $($_.Exception.Message)" @log -Result 'Failed' }
            }
            Set-GsmServerRecord -Record ($original | ConvertFrom-Json)
            if ($wasRunning) { Invoke-GsmServerAction -Name $Name -Action Start -ErrorAction Continue }
            Write-GsmLog -Level ERROR -Message "Verplaatsen van '$Name' naar '$DestinationHost' mislukt: $err. De server staat nog op '$from'." @log -Result 'Failed'
            throw "Verplaatsen van '$Name' naar '$DestinationHost' mislukt ($err). De server staat nog op '$from'$(if ($wasRunning) { ' en draait daar weer' })."
        }

        # 5. Clean up the old host; the back-ups stay there.
        try { Invoke-GsmOnSingleHost -GsmHost $source -ScriptBlock $script:HostScript.RemoveContainer -ArgumentList $rec.Container, $rec.Volume, $true, $tags | Out-Null }
        catch { Write-GsmLog -Level WARNING -Message "Oude container/wereld op '$from' niet verwijderd: $($_.Exception.Message)" -HostName $from -Server $Name -Action 'Move' -Result 'Failed' }
        Write-GsmLog -Message "Server '$Name' verplaatst van '$from' naar '$DestinationHost' ($portText); de back-ups blijven ook op '$from'" -HostName $DestinationHost -Server $Name -Action 'Move' -Result 'Success'
        Get-GameServer -Name $Name
    }
}
