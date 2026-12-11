function New-GameProfile {
    <#
    .SYNOPSIS
        Adds your own game: writes a validated profile to the 'profiles' folder of the configuration.
    .DESCRIPTION
        After this the game can be chosen in New-GameServer and in the web interface, like the
        built-in ones. Built-in games (minecraft-java, unturned) cannot be replaced this way.
        Use Test-GameProfile to check that the image starts and the ready line is right.
    .PARAMETER Port
        One or more "name port/protocol" entries, e.g. 'game 2456/udp', 'query 2457/udp'.
        The first one is the main port. The same number is used in the container and as the
        default host port (the next free one is taken when it is in use).
    .PARAMETER ReadyText
        Text that appears in the server log once the server accepts players. Searched literally.
    .PARAMETER ReadyPattern
        Alternative to ReadyText: a regular expression, for lines that contain changing numbers.
    .PARAMETER Environment
        Environment variables for the container as 'NAME=value' entries, e.g. 'EULA=TRUE'.
    .PARAMETER Description
        One line shown with the game when a server is made, e.g. what players need.
    .PARAMETER JoinHint
        How players join, shown on the server page.
    .PARAMETER BackupPath
        Folders/files inside DataPath to back up. Empty = the whole data folder.
    .EXAMPLE
        New-GameProfile -Id valheim -DisplayName 'Valheim' -Image lloesche/valheim-server -DataPath /config `
            -Port 'game 2456/udp', 'query 2457/udp' -ReadyText 'Game server connected' -MinMemoryGB 4 -MinCpuCores 2 -MinDiskGB 4 `
            -Environment 'SERVER_NAME=Vrienden', 'WORLD_NAME=Wereld'
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Text')]
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$DisplayName,
        [Parameter(Mandatory)][string]$Image,
        [Parameter(Mandatory)][string]$DataPath,
        [Parameter(Mandatory)][string[]]$Port,
        [Parameter(Mandatory, ParameterSetName = 'Text')][string]$ReadyText,
        [Parameter(Mandatory, ParameterSetName = 'Pattern')][string]$ReadyPattern,
        [ValidateRange(1, 256)][int]$MinMemoryGB = 2,
        [ValidateRange(1, 64)][int]$MinCpuCores = 1,
        [ValidateRange(1, 2048)][int]$MinDiskGB = 5,
        [string[]]$Environment = @(),
        [string[]]$BackupPath = @(),
        [ValidateLength(0, 300)][string]$Description = '',
        [ValidateLength(0, 500)][string]$JoinHint = 'Spelers verbinden met het adres en de poort op de pagina van de server.',
        [ValidateRange(60, 7200)][int]$StartupTimeoutSeconds = 300,
        [switch]$Force
    )

    if (Test-Path (Join-Path (Get-GsmBuiltInProfileFolder) "$Id.psd1")) {
        throw "'$Id' is een ingebouwde game en kan niet vervangen worden. Kies een andere Id."
    }
    $file = Join-Path (Get-GsmPath -Name Profiles) "$Id.psd1"
    if ((Test-Path $file) -and -not $Force) {
        throw "Er bestaat al een eigen game '$Id'. Gebruik -Force om hem te vervangen."
    }

    $pattern = if ($PSCmdlet.ParameterSetName -eq 'Text') {
        if (-not $ReadyText.Trim()) { throw 'De klaar-tekst mag niet leeg zijn.' }
        [regex]::Escape($ReadyText.Trim())
    }
    else { $ReadyPattern }

    $gameProfile = [ordered]@{
        Id                    = $Id
        DisplayName           = $DisplayName.Trim()
        Description           = ($Description -replace '[\r\n]+', ' ').Trim()
        JoinHint              = ($JoinHint -replace '[\r\n]+', ' ').Trim()
        Image                 = $Image.Trim()
        DataPath              = $DataPath.Trim()
        Interactive           = $false
        Ports                 = @(ConvertFrom-GsmPortSpec -Spec $Port)
        Environment           = ConvertFrom-GsmEnvironmentSpec -Spec $Environment
        MinResources          = [ordered]@{ MemoryGB = $MinMemoryGB; CpuCores = $MinCpuCores; DiskGB = $MinDiskGB }
        ReadyPattern          = $pattern
        StartupTimeoutSeconds = $StartupTimeoutSeconds
    }
    $paths = @($BackupPath | ForEach-Object { "$_".Trim().Trim('/') } | Where-Object { $_ })
    if ($paths) { $gameProfile.BackupPaths = $paths }
    if (-not $gameProfile.Ports) { throw 'Geef minstens 1 poort op (bv. game 27015/udp).' }

    # Same checks as every profile gets when it is loaded.
    $problems = Test-GsmGameProfile -GameProfile ([hashtable]$gameProfile)
    if ($problems.Count) { throw "Profiel '$Id' is ongeldig: $($problems -join '; ')" }

    if (-not $PSCmdlet.ShouldProcess($Id, 'Game toevoegen')) { return }
    $text = "# Own game profile, made with New-GameProfile on $((Get-Date).ToString('yyyy-MM-dd')) by $(Get-GsmAuditUser).`n" +
        (ConvertTo-GsmPsd1 -Value $gameProfile) + "`n"
    Set-Content -Path "$file.tmp" -Value $text -Encoding utf8
    Move-Item -Path "$file.tmp" -Destination $file -Force
    Write-GsmLog -Message "Game '$Id' ($($gameProfile.Image)) toegevoegd" -Action 'NewGameProfile' -Result 'Success'
    Get-GameProfile -Id $Id
}

function Remove-GameProfile {
    <#
    .SYNOPSIS
        Removes one of your own games. Built-in games cannot be removed, and a game that
        servers still use cannot be removed either.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory, ValueFromPipelineByPropertyName)][string]$Id)
    process {
        $gameProfile = Get-GameProfile -Id $Id
        if ($gameProfile.BuiltIn) { throw "'$Id' is een ingebouwde game en kan niet verwijderd worden." }
        $users = @(Get-GsmServerRecord | Where-Object Game -eq $Id)
        if ($users) { throw "Game '$Id' wordt nog gebruikt door: $($users.Name -join ', '). Verwijder die servers eerst." }
        if ($PSCmdlet.ShouldProcess($Id, 'Game verwijderen')) {
            Remove-Item -Path $gameProfile.Source -Force
            Write-GsmLog -Message "Game '$Id' verwijderd" -Action 'RemoveGameProfile' -Result 'Success'
        }
    }
}

function Test-GameProfile {
    <#
    .SYNOPSIS
        Tries a game on a host: starts its image in a temporary container and waits for the ready line.
    .DESCRIPTION
        The test container publishes no ports and is always removed afterwards, also when the
        test fails. The result contains the last log lines: when the ready line is wrong, the
        right one is usually among them.
        Result: Ready (the ready line appeared), Timeout (still not ready) or Exited (the
        container stopped by itself; see ExitCode and the log).
    .EXAMPLE
        Test-GameProfile -Id valheim -HostName local -TimeoutSeconds 600
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipelineByPropertyName)][string]$Id,
        [Parameter(Mandatory)][string]$HostName,
        [ValidateRange(10, 3600)][int]$TimeoutSeconds
    )
    process {
        $gameProfile = Get-GameProfile -Id $Id
        $gsmHost = Get-GsmHost -Name $HostName
        if (-not $TimeoutSeconds) {
            $TimeoutSeconds = if ($gameProfile.PSObject.Properties['StartupTimeoutSeconds']) { $gameProfile.StartupTimeoutSeconds } else { (Get-GsmSetting).StartupTimeoutSeconds }
        }
        # The same environment, entrypoint and command a real server gets (Java games: the minimum heap).
        $full = New-GsmContainerSpec -Name "test-$Id" -GameProfile $gameProfile -MemoryGB ([int]$gameProfile.MinResources.MemoryGB)
        $spec = @{
            ContainerName = "gsm-test-$Id"
            Image         = $gameProfile.Image
            Environment   = $full.Environment
            Entrypoint    = $full.Entrypoint
            Command       = $full.Command
        }
        $log = @{ HostName = $HostName; Action = 'TestGameProfile' }
        try {
            $r = Invoke-GsmOnSingleHost -GsmHost $gsmHost -ScriptBlock $script:HostScript.ProfileTest -ArgumentList $spec, $gameProfile.ReadyPattern, $TimeoutSeconds
        }
        catch {
            Write-GsmLog -Level ERROR -Message "Test van game '$Id' mislukt: $($_.Exception.Message)" @log -Result 'Failed'
            throw
        }
        $level = if ($r.Result -eq 'Ready') { 'INFO' } else { 'WARNING' }
        Write-GsmLog -Level $level -Message "Test van game '$Id': $($r.Result) na $($r.Seconds) s" @log -Result $r.Result -WarningAction SilentlyContinue
        [pscustomobject]@{
            PSTypeName = 'Gsm.ProfileTest'
            Game       = $Id
            Host       = $HostName
            Result     = $r.Result
            Seconds    = $r.Seconds
            ExitCode   = $r.ExitCode
            LogTail    = @($r.LogTail)
        }
    }
}
