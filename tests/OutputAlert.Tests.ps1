BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    function New-Line { param([string]$Text) [pscustomobject]@{ Text = $Text } }
    # The helpers are private to the module.
    function Find-GsmOutputAlert { param($Lines, $Rules) InModuleScope GameServerManager -Parameters @{ L = $Lines; R = $Rules } { param($L, $R) Find-GsmOutputAlert -Lines $L -Rules $R } }
    function Select-GsmOutputAlertToLog { param($Alerts, $State, $RepeatMinutes, $Now)
        InModuleScope GameServerManager -Parameters @{ A = $Alerts; S = $State; M = $RepeatMinutes; N = $Now } { param($A, $S, $M, $N) Select-GsmOutputAlertToLog -Alerts $A -State $S -RepeatMinutes $M -Now $N } }
    function Format-GsmOutputAlertMessage { param($Server, $Alert) InModuleScope GameServerManager -Parameters @{ S = $Server; A = $Alert } { param($S, $A) Format-GsmOutputAlertMessage -Server $S -Alert $A } }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Find-GsmOutputAlert' {
    BeforeAll {
        $script:mcRules = InModuleScope GameServerManager { @((Get-GameProfile -Id minecraft-java).OutputAlerts) }
    }
    It 'recognises Minecraft lag before the general warning rule, and counts the lines' {
        $lines = @(
            New-Line "[10:30:21] [Server thread/WARN]: Can't keep up! Is the server overloaded? Running 5136ms or 102 ticks behind"
            New-Line "[10:31:21] [Server thread/WARN]: Can't keep up! Is the server overloaded? Running 5592ms or 111 ticks behind"
            New-Line '[10:32:00] [Server thread/INFO]: Steve joined the game'
        )
        $a = @(Find-GsmOutputAlert -Lines $lines -Rules $mcRules)
        $a | Should -HaveCount 1
        $a[0].Id | Should -Be 'lag'
        $a[0].Count | Should -Be 2
        $a[0].Text | Should -BeLike '*5136ms*'
    }
    It 'leaves known harmless lines out, and finds errors and other warnings' {
        $lines = @(
            New-Line '[x] [Server thread/WARN]: Ambiguity between arguments [teleport, location] and [teleport, destination]'
            New-Line '[x] [Server thread/WARN]: Steve moved too quickly! 12,0,3'
            New-Line '[x] [Server thread/ERROR]: Encountered an unexpected exception'
        )
        $a = @(Find-GsmOutputAlert -Lines $lines -Rules $mcRules)
        ($a.Id | Sort-Object) -join ',' | Should -Be 'error,warning'
        ($a | Where-Object Id -eq 'warning').Count | Should -Be 1
        ($a | Where-Object Id -eq 'error').Level | Should -Be 'ERROR'
    }
    It 'ignores the harmless shader and memory lines of Unturned' {
        $rules = InModuleScope GameServerManager { @((Get-GameProfile -Id unturned).OutputAlerts) }
        $lines = @(
            New-Line "WARNING: Shader Unsupported: 'Standard' - All subshaders removed"
            New-Line 'ERROR: Shader Standard shader is not supported on this GPU (none of subshaders/fallbacks are suitable)'
            New-Line '        64B: 188 Subsections = 48128 buckets. Failed count: 210720'
        )
        @(Find-GsmOutputAlert -Lines $lines -Rules $rules) | Should -HaveCount 0
        @(Find-GsmOutputAlert -Lines @(New-Line 'NullReferenceException: Object reference not set') -Rules $rules)[0].Id | Should -Be 'exception'
    }
}

Describe 'Select-GsmOutputAlertToLog' {
    BeforeAll {
        $script:t0 = [datetime]'2026-12-09 10:00:00'
        function New-Alert { param($Count = 1) [pscustomobject]@{ Id = 'lag'; Level = 'WARNING'; Message = 'Overbelast'; Count = $Count; Text = 'Can''t keep up!' } }
    }
    It 'logs the same kind once per period and counts what it held back' {
        $state = @{}
        @(Select-GsmOutputAlertToLog -Alerts (New-Alert 2) -State $state -RepeatMinutes 15 -Now $t0)[0].Count | Should -Be 2
        @(Select-GsmOutputAlertToLog -Alerts (New-Alert 3) -State $state -RepeatMinutes 15 -Now $t0.AddMinutes(5)) | Should -HaveCount 0
        $state['lag'].Suppressed | Should -Be 3
        $next = @(Select-GsmOutputAlertToLog -Alerts (New-Alert 1) -State $state -RepeatMinutes 15 -Now $t0.AddMinutes(16))
        $next[0].Count | Should -Be 4
        $state['lag'].Suppressed | Should -Be 0
    }
    It 'writes a message with the meaning, the count and the line itself' {
        $m = Format-GsmOutputAlertMessage -Server 'survival' -Alert (New-Alert 3)
        $m | Should -Be "Server 'survival': Overbelast (3 keer sinds de vorige melding). De server schreef: Can't keep up!"
        Format-GsmOutputAlertMessage -Server 's' -Alert ([pscustomobject]@{ Message = 'X'; Count = 1; Text = 'a' * 400 }) | Should -BeLike '*a...'
    }
}

Describe 'Profile rules for output alerts' {
    It 'refuses a broken rule' {
        InModuleScope GameServerManager {
            $base = @{ Id = 'x'; DisplayName = 'x'; Image = 'x'; DataPath = '/d'; ReadyPattern = 'r' }
            $bad = $base.Clone(); $bad.OutputAlerts = @(@{ Id = 'Lag!'; Level = 'INFO'; Pattern = '(' })
            $p = Test-GsmGameProfile -GameProfile $bad
            ($p -join ';') | Should -BeLike '*ongeldige Id*'
            ($p -join ';') | Should -BeLike '*WARNING of ERROR*'
            ($p -join ';') | Should -BeLike '*Message ontbreekt*'
            ($p -join ';') | Should -BeLike '*Pattern is geen geldig patroon*'
        }
    }
}

Describe 'Invoke-GameServerMonitor with output alerts' {
    BeforeEach {
        InModuleScope GameServerManager {
            Get-ChildItem (Get-GsmPath -Name Servers) -Filter *.json | Remove-Item
            Get-ChildItem (Get-GsmPath -Name Logs) -File -Recurse -Filter *.jsonl -ErrorAction SilentlyContinue | Remove-Item
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; Ports = @(); DesiredState = 'Running'; ReadyForStart = '2026-12-09T09:00:00Z' })
        }
        $script:settingsFile = InModuleScope GameServerManager { Get-GsmPath -Name Settings }
        $script:savedSettings = Get-Content $settingsFile -Raw
        $s = $savedSettings | ConvertFrom-Json -AsHashtable; $s.OutputAlerts = @{ Enabled = $true; RepeatMinutes = 15 }
        $s | ConvertTo-Json -Depth 6 | Set-Content $settingsFile
        $script:outLines = @()
        $script:sinceAsked = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            foreach ($h in $GsmHost) {
                $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
                $out = $null
                if ($kind -eq 'MonitorState') {
                    $out = [pscustomobject]@{ Container = 'gsm-mc'; Exists = $true; Running = $true; Ready = $true; ExitCode = 0; StartedAt = '2026-12-09T09:00:00Z'; UptimeSeconds = 500 }
                }
                elseif ($kind -eq 'OutputSince') {
                    $item = @($ArgumentMap[$h.Name][0])[0]
                    $script:sinceAsked.Add("$($item.Since)")
                    $out = [pscustomobject]@{ Container = $item.Container; Ok = $true; Lines = @($script:outLines) }
                }
                [pscustomobject]@{ Host = $h.Name; Success = $true; Output = $out; Error = $null }
            }
        }
    }
    AfterEach { $savedSettings | Set-Content $settingsFile }

    It 'logs a lag warning from the server output, reading only lines it has not seen' {
        $script:outLines = @("2026-12-09T10:30:21.301681752Z [10:30:21] [Server thread/WARN]: Can't keep up! Is the server overloaded? Running 5136ms or 102 ticks behind")
        Invoke-GameServerMonitor | Out-Null
        $sinceAsked[0] | Should -Be '2026-12-09T09:00:00Z'
        $e = @(Get-GsmLog -Server 'mc' -Level WARNING | Where-Object action -eq 'Output')
        $e | Should -HaveCount 1
        $e[0].result | Should -Be 'Warning'
        $e[0].message | Should -BeLike "*kan het niet bijhouden*Can't keep up!*"
        # Docker returns the last line again ('since' is inclusive): it is not counted twice.
        Invoke-GameServerMonitor | Out-Null
        $sinceAsked[1] | Should -Be '2026-12-09T10:30:21.301681752Z'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).OutputAlerts.lag.Suppressed | Should -Be 0
    }
    It 'holds back the same warning within 15 minutes, and counts it in the next one' {
        $script:outLines = @("2026-12-09T10:30:21Z [Server thread/WARN]: Can't keep up! A")
        Invoke-GameServerMonitor | Out-Null
        $script:outLines = @("2026-12-09T10:31:21Z [Server thread/WARN]: Can't keep up! B", "2026-12-09T10:32:21Z [Server thread/WARN]: Can't keep up! C")
        Invoke-GameServerMonitor | Out-Null
        @(Get-GsmLog -Server 'mc' | Where-Object action -eq 'Output') | Should -HaveCount 1
        InModuleScope GameServerManager {
            $rec = Get-GsmServerRecord -Name 'mc'
            $rec.OutputAlerts.lag.Suppressed | Should -Be 2
            $rec.OutputAlerts.lag.LastLogged = (Get-Date).AddMinutes(-20).ToString('o')
            Save-GsmServerRecord -Record $rec
        }
        $script:outLines = @("2026-12-09T10:50:00Z [Server thread/WARN]: Can't keep up! D")
        Invoke-GameServerMonitor | Out-Null
        $all = @(Get-GsmLog -Server 'mc' | Where-Object action -eq 'Output')
        $all | Should -HaveCount 2
        ($all.message -join "`n") | Should -BeLike '*(3 keer sinds de vorige melding)*'
    }
    It 'does not read the output when OutputAlerts is off' {
        $s = $savedSettings | ConvertFrom-Json -AsHashtable; $s.OutputAlerts = @{ Enabled = $false; RepeatMinutes = 15 }
        $s | ConvertTo-Json -Depth 6 | Set-Content $settingsFile
        $script:outLines = @("2026-12-09T10:30:21Z [Server thread/WARN]: Can't keep up! A")
        Invoke-GameServerMonitor | Out-Null
        $sinceAsked | Should -HaveCount 0
        @(Get-GsmLog -Server 'mc' | Where-Object action -eq 'Output') | Should -HaveCount 0
    }
    It 'skips games without OutputAlerts (Factorio) instead of failing the monitor round' {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'fa'; Game = 'factorio'; Host = 'local'; Container = 'gsm-mc'; Ports = @(); DesiredState = 'Running' })
            Remove-GsmServerRecord -Name 'mc'
        }
        $script:outLines = @("2026-12-09T10:30:21Z [Server thread/WARN]: Can't keep up! A")
        { Invoke-GameServerMonitor -ErrorAction Stop | Out-Null } | Should -Not -Throw
        $sinceAsked | Should -HaveCount 0
    }
    It 'sends server warnings to Discord as their own events' {
        InModuleScope GameServerManager {
            (Get-GsmNotificationEvent -Entry @{ action = 'Output'; result = 'Warning' }).Title | Should -Be 'Waarschuwing van de server'
            (Get-GsmNotificationEvent -Entry @{ action = 'Output'; result = 'Error' }).Key | Should -Be 'Output/Error'
            'Output/Warning' | Should -BeIn (Get-GsmSetting).Notifications.Events
        }
    }
}
