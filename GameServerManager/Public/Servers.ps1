function New-GameServer {
    <#
    .SYNOPSIS
        Installs a new game server in a Docker container on a chosen host.
    .DESCRIPTION
        Checks the name, the host's free RAM/CPU/disk and the ports before anything is created.
        If a check fails, nothing is created and the error says why
        (for example "Onvoldoende RAM: 2 GB vrij, 4 GB nodig").
    .PARAMETER Port
        Optional host ports per profile port name, e.g. @{ game = 25570 }.
        Ports you leave out get the profile default or the next free port.
    .EXAMPLE
        New-GameServer -Name survival -Game minecraft-java -HostName local -MemoryGB 4
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Game,
        [Parameter(Mandatory)][string]$HostName,
        [hashtable]$Port = @{},
        [securestring]$Password,
        # Steam Game Server Login Token (Unturned): needed to join over the Internet. See docs/unturned-gslt.md
        [securestring]$LoginToken,
        # Turn cheats on (Unturned: needed to give items, vehicles and experience).
        [switch]$Cheats,
        # Java games (Minecraft): how far the memory may grow; it starts small. Other games take
        # what they need. Default: the game's RecommendedMemoryGB. Change later with Set-GameServerMemory.
        [ValidateRange(1, 256)][int]$MemoryGB,
        [ValidateRange(0, 1440)][int]$AutosaveMinutes = 15,
        [ValidateRange(0, 10080)][int]$BackupIntervalMinutes = 360,
        [ValidateRange(1, 100)][int]$BackupRetention = 7,
        [switch]$NoStart
    )

    $log = @{ HostName = $HostName; Server = $Name; Action = 'NewServer' }

    if (-not (Test-GsmServerName $Name)) {
        throw "Ongeldige servernaam '$Name': gebruik 2-31 kleine letters, cijfers of '-', beginnend met een letter of cijfer."
    }
    # Checking the name and ports and creating the server happen under one lock: two installs at
    # the same time (web page and prompt) can never get the same name or port.
    $lock = Enter-GsmLock -Name 'new-server' -TimeoutSeconds 900
    try {
        if (Get-GsmServerRecord -Name $Name) {
            throw "Er bestaat al een server met de naam '$Name'."
        }

        $gameProfile = Get-GameProfile -Id $Game
        $plainPassword = $null
        $hasPasswordFile = [bool]($gameProfile.PSObject.Properties['PasswordFile'] -and $gameProfile.PasswordFile)
        $hasPasswordEnv = [bool]($gameProfile.PSObject.Properties['PasswordEnv'] -and $gameProfile.PasswordEnv)
        if ($Password) {
            $plainPassword = [System.Net.NetworkCredential]::new('', $Password).Password
            if (-not (Test-GsmPasswordValue $plainPassword)) {
                throw "Ongeldig wachtwoord: gebruik 1-64 tekens zonder spaties of aanhalingstekens."
            }
            if (-not $hasPasswordFile -and -not $hasPasswordEnv) {
                $alt = if ($gameProfile.PSObject.Properties['Whitelist']) { " Gebruik de whitelist: Add-GameServerWhitelist -Name $Name -Player <speler>." } else { '' }
                throw "Game '$Game' ondersteunt geen serverwachtwoord.$alt"
            }
        }
        $plainToken = $null
        if ($LoginToken) {
            $plainToken = [System.Net.NetworkCredential]::new('', $LoginToken).Password
            if (-not ($gameProfile.PSObject.Properties['LoginTokenFile'] -and $gameProfile.LoginTokenFile)) {
                throw "Game '$Game' gebruikt geen Steam login token (GSLT)."
            }
            if (-not (Test-GsmLoginTokenValue $plainToken)) {
                throw 'Ongeldige login token: verwacht 16-64 letters en cijfers (kopieer de token van steamcommunity.com/dev/managegameservers).'
            }
        }
        $gsmHost = Get-GsmHost -Name $HostName
        $settings = Get-GsmSetting

        # 1. Resources
        $minMemory = [int]$gameProfile.MinResources.MemoryGB
        if (-not $MemoryGB) {
            $recommended = Get-GsmOptional $gameProfile 'RecommendedMemoryGB'
            $MemoryGB = if ($recommended) { [int]$recommended } else { 2 * $minMemory }
        }
        if ($MemoryGB -lt $minMemory) { throw "$($gameProfile.DisplayName) heeft minstens $minMemory GB nodig (MemoryGB is hoe ver het geheugen mag groeien)." }
        # MemoryGB is how far it may grow, not a reservation: the host only needs the game's minimum free now.
        $required = @{
            MemoryGB = $minMemory
            CpuCores = $gameProfile.MinResources.CpuCores
            DiskGB   = $gameProfile.MinResources.DiskGB
        }
        $available = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Resources
        $check = Test-GsmResourceRequirement -Available $available -Required $required
        if (-not $check.Ok) {
            $reason = $check.Problems -join '; '
            Write-GsmLog -Level WARNING -Message "Server '$Name' niet aangemaakt op '$HostName': $reason" @log -Result 'Rejected'
            throw "Server '$Name' niet aangemaakt op host '$HostName'. $reason"
        }

        # 2. Ports: bound on the host + reserved by our other servers on that host (also stopped ones)
        $used = Get-GsmUsedPort -GsmHost $gsmHost
        try {
            $ports = Resolve-GsmPortMapping -ProfilePorts $gameProfile.Ports -Requested $Port -UsedPorts $used -SearchRange $settings.PortSearchRange
        }
        catch {
            Write-GsmLog -Level WARNING -Message "Server '$Name' niet aangemaakt: $($_.Exception.Message)" @log -Result 'Rejected'
            throw "Server '$Name' niet aangemaakt op host '$HostName'. $($_.Exception.Message)"
        }

        # 3. Container spec
        $containerName = Get-GsmContainerName $Name
        $volumeName = Get-GsmVolumeName $Name
        $spec = New-GsmContainerSpec -Name $Name -GameProfile $gameProfile -Ports $ports -MemoryGB $MemoryGB -Password $plainPassword

        $portText = ($ports | ForEach-Object { "$($_.Name) $($_.Protocol.ToUpper()) $($_.HostPort)" }) -join ', '
        if (-not $PSCmdlet.ShouldProcess("$Name op $HostName ($portText)", 'Gameserver aanmaken')) { return }

        # 4. Create; clean up the container if anything after this point fails. A volume that was
        #    already there holds a kept world (server recreated with the same name): never delete it.
        $volumeExisted = [bool](Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.VolumeExists -ArgumentList $volumeName)
        if ($volumeExisted) { Write-GsmLog -Message "Bestaande wereld '$volumeName' wordt hergebruikt" @log -Result 'Success' }
        try {
            $containerId = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.CreateContainer -ArgumentList @(, $spec)
            if ($plainPassword -and $hasPasswordFile) {
                # e.g. Unturned: "Password <x>" in Servers/<name>/Server/Commands.dat, before the first start.
                $pf = $gameProfile.PasswordFile
                Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.SetConfigLine -ArgumentList $volumeName,
                    (Expand-GsmProfileValue -Value $pf.Path -ServerName $Name), $pf.Key, $plainPassword, $settings.Backup.HelperImage | Out-Null
            }
            if ($plainToken) {
                $tf = $gameProfile.LoginTokenFile
                Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.SetConfigLine -ArgumentList $volumeName,
                    (Expand-GsmProfileValue -Value $tf.Path -ServerName $Name), $tf.Key, $plainToken, $settings.Backup.HelperImage | Out-Null
            }
            $hasCheats = [bool]($gameProfile.PSObject.Properties['CheatsFile'] -and $gameProfile.CheatsFile)
            if ($Cheats -and $hasCheats) {
                $cf = $gameProfile.CheatsFile
                Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.SetConfigLine -ArgumentList $volumeName,
                    (Expand-GsmProfileValue -Value $cf.Path -ServerName $Name), $cf.Key, '', $settings.Backup.HelperImage | Out-Null
            }
            $record = [ordered]@{
                Name            = $Name
                Game            = $Game
                Host            = $HostName
                Container       = $containerName
                ContainerId     = $containerId
                Volume          = $volumeName
                Ports           = @($ports)
                MemoryGB        = $MemoryGB
                # Only whether there is a password: the password itself stays in the game's own config.
            PasswordSet     = [bool]$plainPassword
                Image           = $gameProfile.Image
                AutosaveMinutes = $AutosaveMinutes
                Backup          = [ordered]@{ IntervalMinutes = $BackupIntervalMinutes; Retention = $BackupRetention }
                DesiredState    = 'Stopped'
                RestartAttempts = @()
                RecoveryFailed  = $false
                LastRecoveredAt = $null
                LastStartedBy   = $null
                LastSaveAt      = $null
                LastBackup      = $null
                LastMonitorStatus = $null
                ReadyForStart   = $null
                # Only whether a token is set; the token itself stays in the server's own config file.
                LoginTokenSet   = [bool]$plainToken
                Cheats          = [bool]($Cheats -and $hasCheats)
                CreatedAt       = (Get-Date).ToString('o')
                CreatedBy       = Get-GsmAuditUser
            }
            Save-GsmServerRecord -Record $record
        }
        catch {
            $err = $_.Exception.Message
            try {
                Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.RemoveContainer -ArgumentList $containerName, $volumeName, (-not $volumeExisted) | Out-Null
            }
            catch { Write-GsmLog -Level WARNING -Message "Opruimen na mislukte installatie mislukt: $($_.Exception.Message)" @log -Result 'Failed' }
            Remove-GsmServerRecord -Name $Name
            Write-GsmLog -Level ERROR -Message "Installatie van '$Name' mislukt: $err" @log -Result 'Failed'
            throw "Installatie van '$Name' mislukt: $err"
        }
    }
    finally { $lock.Dispose() }

    Write-GsmLog -Message "Server '$Name' ($Game) aangemaakt op '$HostName' met poorten $portText" @log -Result 'Success'

    if (-not $NoStart) {
        Start-GameServer -Name $Name | Out-Null
    }
    Get-GameServer -Name $Name
}

function Get-GameServer {
    <#
    .SYNOPSIS
        Lists game servers with their live status, querying all hosts in parallel.
    .DESCRIPTION
        Status: Running, Stopped, Crashed (stopped while it should run), Recovered
        (restarted by the monitor), Missing (container gone) or Unknown (host unreachable).
        Players comes from the monitor's last Steam query (games that have one).
    .EXAMPLE
        Get-GameServer | Format-Table Name, Game, Host, Status, Players
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)][string[]]$Name,
        [string]$HostName
    )

    $records = @(Get-GsmServerRecord)
    if ($Name) {
        $missing = @($Name | Where-Object { $_ -notin @($records | ForEach-Object Name) })
        if ($missing) { throw "Onbekende server(s): $($missing -join ', ')" }
        $records = @($records | Where-Object Name -in $Name)
    }
    if ($HostName) { $records = @($records | Where-Object Host -eq $HostName) }
    if (-not $records) { return }

    $hostNames = @($records.Host | Sort-Object -Unique)
    $knownHosts = @(Get-GsmHost)
    $hosts = @($knownHosts | Where-Object Name -in $hostNames)
    $stateByHost = @{}
    $errorByHost = @{}
    if ($hosts) {
        foreach ($r in Invoke-GsmOnHost -GsmHost $hosts -ScriptBlock $script:HostScript.ContainerState) {
            if ($r.Success) { $stateByHost[$r.Host] = @($r.Output) }
            else { $errorByHost[$r.Host] = $r.Error }
        }
    }

    $javaGames = @(Get-GameProfile | Where-Object { (Get-GsmOptional $_ 'JavaHeap') -or (Get-GsmOptional $_ 'MemoryEnv') } | ForEach-Object Id)
    foreach ($rec in $records | Sort-Object Host, Name) {
        $reachable = $stateByHost.ContainsKey($rec.Host)
        $container = if ($reachable) { $stateByHost[$rec.Host] | Where-Object { $_ -and $_.Container -eq $rec.Container } | Select-Object -First 1 } else { $null }
        [pscustomobject]@{
            PSTypeName   = 'Gsm.GameServer'
            Name         = $rec.Name
            Game         = $rec.Game
            Host         = $rec.Host
            Status       = Get-GsmServerStatus -Record $rec -Container $container -HostReachable $reachable
            Ports        = (@($rec.Ports) | ForEach-Object { "$($_.Protocol)/$($_.HostPort)" }) -join ', '
            DesiredState = $rec.DesiredState
            StartedAt    = if ($container) { $container.StartedAt } else { $null }
            LastUpdate   = $rec.LastUpdate
            # Java games: how far the memory may grow (it starts small). Other games: $null, they take what they need.
            MaxMemoryGB  = if ($rec.Game -in $javaGames) { Get-GsmOptional $rec 'MemoryGB' } else { $null }
            BackupCopyTo = Get-GsmOptional $rec.Backup 'CopyToHost'
            UpdateAvailable = [bool]((Get-GsmOptional $rec 'UpdateCheck') -and $rec.UpdateCheck.Available)
            UpdateCheck  = Get-GsmOptional $rec 'UpdateCheck'
            # From the last monitor round (games with a Steam query): "2/24", or $null.
            Players      = if ($container -and $container.Running -and $rec.LastQuery -and $rec.LastQuery.Responding) { "$($rec.LastQuery.Players)/$($rec.LastQuery.MaxPlayers)" } else { $null }
            ExitCode     = if ($container -and -not $container.Running) { $container.ExitCode } else { $null }
            Error        = if ($errorByHost.ContainsKey($rec.Host)) { $errorByHost[$rec.Host] } elseif ($rec.Host -notin @($knownHosts | ForEach-Object Name)) { "Host '$($rec.Host)' staat niet meer in hosts.csv" } else { $null }
        }
    }
}

function Start-GameServer {
    <#
    .SYNOPSIS
        Starts one or more game servers (hosts are handled in parallel).
    .EXAMPLE
        Get-GameServer | Where-Object Status -eq 'Stopped' | Start-GameServer
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Name)
    begin { $all = [System.Collections.Generic.List[string]]::new() }
    process { foreach ($n in $Name) { if ($PSCmdlet.ShouldProcess($n, 'Start')) { $all.Add($n) } } }
    end { if ($all.Count) { Invoke-GsmServerAction -Name $all -Action Start } }
}

function Stop-GameServer {
    <#
    .SYNOPSIS
        Stops one or more game servers gracefully (hosts are handled in parallel).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Name)
    begin { $all = [System.Collections.Generic.List[string]]::new() }
    process { foreach ($n in $Name) { if ($PSCmdlet.ShouldProcess($n, 'Stop')) { $all.Add($n) } } }
    end { if ($all.Count) { Invoke-GsmServerAction -Name $all -Action Stop } }
}

function Remove-GameServer {
    <#
    .SYNOPSIS
        Removes a game server's container and, unless -KeepData is given, its world data.
        Backups are kept unless -RemoveBackups is given.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Name,
        [switch]$KeepData,
        [switch]$RemoveBackups
    )
    process {
        foreach ($n in $Name) {
            $rec = Get-GsmServerRecord -Name $n
            if (-not $rec) { throw "Onbekende server '$n'." }
            $what = if ($KeepData) { 'Container verwijderen (data behouden)' } else { 'Container EN wereld-data verwijderen' }
            if (-not $PSCmdlet.ShouldProcess("$n op $($rec.Host)", $what)) { continue }

            $gsmHost = Get-GsmHost -Name $rec.Host
            try {
                $tags = [string[]]@((Get-GsmImageTag -Name $n -Which current), (Get-GsmImageTag -Name $n -Which previous))
                Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.RemoveContainer -ArgumentList $rec.Container, $rec.Volume, (-not $KeepData), $tags | Out-Null
                if ($RemoveBackups) {
                    $cfg = (Get-GsmSetting).Backup
                    Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.BackupDelete -ArgumentList $cfg.Volume, $n, ([string[]]@()), $true, $cfg.HelperImage | Out-Null
                    $copyHost = Get-GsmOptional $rec.Backup 'CopyToHost'
                    if ($copyHost) {
                        try { Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $copyHost) -ScriptBlock $script:HostScript.BackupDelete -ArgumentList $cfg.Volume, $n, ([string[]]@()), $true, $cfg.HelperImage | Out-Null }
                        catch { Write-GsmLog -Level WARNING -Message "Kopieën op '$copyHost' niet verwijderd: $($_.Exception.Message)" -HostName $rec.Host -Server $n -Action 'RemoveServer' -Result 'Failed' }
                    }
                }
            }
            catch {
                Write-GsmLog -Level ERROR -Message "Verwijderen van '$n' mislukt: $($_.Exception.Message)" -HostName $rec.Host -Server $n -Action 'RemoveServer' -Result 'Failed'
                throw
            }
            Remove-GsmServerRecord -Name $n
            Write-GsmLog -Message "Server '$n' verwijderd (data behouden: $([bool]$KeepData), back-ups verwijderd: $([bool]$RemoveBackups))" -HostName $rec.Host -Server $n -Action 'RemoveServer' -Result 'Success'
        }
    }
}

function Test-GameServerHealth {
    <#
    .SYNOPSIS
        Healthcheck: is the container running, has the profile's "ready" line appeared, and (for
        games with a Steam query) does the game answer the query?
    .DESCRIPTION
        QueryOk is $null for games without a query (Minecraft) or when the server is not ready.
    .EXAMPLE
        Test-GameServerHealth survival
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Name)
    process {
        foreach ($n in $Name) {
            $rec = Get-GsmServerRecord -Name $n
            if (-not $rec) { throw "Onbekende server '$n'." }
            $gameProfile = Get-GameProfile -Id $rec.Game
            $gsmHost = Get-GsmHost -Name $rec.Host
            $h = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Health -ArgumentList $rec.Container, $gameProfile.ReadyPattern
            $queryOk = $null
            $players = $null
            if ($h.Running -and $h.Ready -and (Get-GsmQueryPort -Record $rec -GameProfile $gameProfile)) {
                $q = Test-GameServerQuery -Name $n -TimeoutMilliseconds (Get-GsmSetting).Query.TimeoutMilliseconds
                $queryOk = $q.Responding
                $players = $q.Players
            }
            [pscustomobject]@{
                PSTypeName = 'Gsm.Health'
                Name       = $n
                Host       = $rec.Host
                Running    = $h.Running
                Ready      = $h.Ready
                QueryOk    = $queryOk
                Players    = $players
                Healthy    = ($h.Running -and $h.Ready -and $queryOk -ne $false)
                ExitCode   = $h.ExitCode
            }
        }
    }
}

function Set-GameServerLoginToken {
    <#
    .SYNOPSIS
        Sets, replaces or removes (-Clear) the Steam Game Server Login Token (GSLT) of an Unturned server.
    .DESCRIPTION
        The server reads the token when it starts. With -Restart a running server is stopped
        and started again right away. A wrong token blocks the server completely (it waits for
        Steam forever), so -Clear removes it again. How to get a token: docs/unturned-gslt.md
    .EXAMPLE
        Set-GameServerLoginToken -Name vrienden -LoginToken (Read-Host -AsSecureString 'GSLT') -Restart
    .EXAMPLE
        Set-GameServerLoginToken -Name vrienden -Clear -Restart
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Set')]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, ParameterSetName = 'Set')][securestring]$LoginToken,
        [Parameter(Mandatory, ParameterSetName = 'Clear')][switch]$Clear,
        [switch]$Restart
    )
    $rec = Get-GsmServerRecord -Name $Name
    if (-not $rec) { throw "Onbekende server '$Name'." }
    $gameProfile = Get-GameProfile -Id $rec.Game
    if (-not ($gameProfile.PSObject.Properties['LoginTokenFile'] -and $gameProfile.LoginTokenFile)) {
        throw "Game '$($rec.Game)' gebruikt geen Steam login token (GSLT)."
    }
    $plain = $null
    if (-not $Clear) {
        $plain = [System.Net.NetworkCredential]::new('', $LoginToken).Password
        if (-not (Test-GsmLoginTokenValue $plain)) {
            throw 'Ongeldige login token: verwacht 16-64 letters en cijfers (kopieer de token van steamcommunity.com/dev/managegameservers).'
        }
    }
    $what = if ($Clear) { 'Steam login token verwijderen' } else { 'Steam login token instellen' }
    if (-not $PSCmdlet.ShouldProcess($Name, $what)) { return }

    $log = @{ HostName = $rec.Host; Server = $Name; Action = 'SetLoginToken' }
    $tf = $gameProfile.LoginTokenFile
    $path = Expand-GsmProfileValue -Value $tf.Path -ServerName $Name
    $helper = (Get-GsmSetting).Backup.HelperImage
    $gsmHost = Get-GsmHost -Name $rec.Host
    if ($Clear) {
        Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.RemoveConfigLine -ArgumentList $rec.Volume, $path, $tf.Key, $helper | Out-Null
    }
    else {
        Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.SetConfigLine -ArgumentList $rec.Volume, $path, $tf.Key, $plain, $helper | Out-Null
    }
    $null = Update-GsmServerRecord -Name $Name -Property @{ LoginTokenSet = (-not $Clear) }
    $done = if ($Clear) { 'verwijderd' } else { 'ingesteld' }
    Write-GsmLog -Message "Steam login token $done voor '$Name'" @log -Result 'Success'

    $running = (Get-GameServer -Name $Name).Status -in 'Running', 'Recovered'
    if ($running -and $Restart) {
        Stop-GameServer -Name $Name | Out-Null
        Start-GameServer -Name $Name | Out-Null
    }
    elseif ($running) {
        Write-Warning "De wijziging wordt pas gebruikt na een herstart van '$Name'."
    }
}

function Get-GameServerJoinInfo {
    <#
    .SYNOPSIS
        Shows how players can join a server: address and port, Server Code, password, and
        what is still missing to join over the Internet.
    .EXAMPLE
        Get-GameServerJoinInfo vrienden
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name)

    process {
        $rec = Get-GsmServerRecord -Name $Name
        if (-not $rec) { throw "Onbekende server '$Name'." }
        $gameProfile = Get-GameProfile -Id $rec.Game
        $gsmHost = Get-GsmHost -Name $rec.Host
        $status = (Get-GameServer -Name $Name).Status
        $running = $status -in 'Running', 'Recovered'

        # Address: for the local host its LAN address(es), otherwise the address from hosts.csv.
        $addresses = @($gsmHost.Address)
        if ($gsmHost.Transport -eq 'Local') {
            try { $addresses = @(Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.Addresses) } catch { Write-Debug $_ }
        }
        $port = @($rec.Ports)[0]

        $code = $null
        $hasCode = [bool]($gameProfile.PSObject.Properties['ServerCodePattern'] -and $gameProfile.ServerCodePattern)
        if ($hasCode -and $running) {
            try { $code = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.LogMatch -ArgumentList $rec.Container, $gameProfile.ServerCodePattern }
            catch { Write-Debug $_ }
        }

        $tokenProblem = $false
        $hasTokenCheck = [bool]($gameProfile.PSObject.Properties['LoginTokenErrorPattern'] -and $gameProfile.LoginTokenErrorPattern)
        if ($hasTokenCheck -and $rec.LoginTokenSet -and $running -and -not $code) {
            try { $tokenProblem = [bool](Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.LogMatch -ArgumentList $rec.Container, $gameProfile.LoginTokenErrorPattern) }
            catch { Write-Debug $_ }
        }

        $usesToken = [bool]($gameProfile.PSObject.Properties['LoginTokenFile'] -and $gameProfile.LoginTokenFile)
        $notes = [System.Collections.Generic.List[string]]::new()
        if (-not $running) { $notes.Add('De server draait niet.') }
        if ($usesToken -and -not $rec.LoginTokenSet) {
            $notes.Add('Geen Steam login token (GSLT): alleen spelers in hetzelfde netwerk kunnen verbinden. Zie docs/unturned-gslt.md.')
        }
        if ($tokenProblem) {
            $notes.Add('De Steam login token is ongeldig of ingetrokken: de server blijft wachten op Steam en niemand kan verbinden. Stel een nieuwe token in of verwijder hem.')
        }
        elseif ($hasCode -and $running -and -not $code) { $notes.Add('Server Code nog niet beschikbaar: de server is nog aan het opstarten.') }
        if ($hasCode -and -not $rec.LoginTokenSet) { $notes.Add('Zonder login token verandert de Server Code bij elke start.') }
        $internet = if ($hasCode) { 'met de Server Code (Connect Directly), zonder port forwarding' }
                    else { "met port forwarding van $($port.Protocol.ToUpper()) $($port.HostPort) naar deze host, of via Tailscale/ZeroTier" }
        $notes.Add("Over het internet: $internet.")

        [pscustomobject]@{
            PSTypeName       = 'Gsm.JoinInfo'
            Name             = $Name
            Game             = $rec.Game
            Status           = $status
            Addresses        = @($addresses | ForEach-Object { "${_}:$($port.HostPort)" })
            Protocol         = $port.Protocol
            ServerCode       = $code
            PasswordRequired = [bool]$rec.PasswordSet
            LoginTokenSet    = [bool]$rec.LoginTokenSet
            LoginTokenValid  = if ($tokenProblem) { $false } elseif ($rec.LoginTokenSet -and $code) { $true } else { $null }
            Notes            = @($notes)
        }
    }
}
