#Requires -Version 7.4
<#
.SYNOPSIS
    Checks the server lifecycle against real Docker with a stand-in game (fakegame.psd1), in seconds.
.DESCRIPTION
    Covers what is hard to unit test: a stop while the monitor runs in another process, 'shutdown'
    from the console, crash and restart, fixed version and memory limit, update with backup and
    rollback, repair of a missing container, RAM check on start, rollback of a failed restore,
    remove with -Force, and the login lockout. Needs Docker on this machine and the alpine image.
    Uses a temporary config folder; leaves no containers behind.
.EXAMPLE
    ./tests/Integration/Invoke-LifecycleCheck.ps1
#>
$ErrorActionPreference = 'Stop'
$env:GSM_HOME = Join-Path ([IO.Path]::GetTempPath()) ('gsm-lifecycle-' + [guid]::NewGuid())
Import-Module (Join-Path $PSScriptRoot '..' '..' 'GameServerManager') -Force
$modulePath = (Get-Module GameServerManager).ModuleBase
$root = Initialize-GsmConfig
Copy-Item (Join-Path $PSScriptRoot 'fakegame.psd1') (Join-Path $root 'profiles')
$s = Get-Content (Join-Path $root 'settings.json') | ConvertFrom-Json -AsHashtable
$s.StopTimeoutSeconds = 10; $s.StopWaitForReadySeconds = 15
$s | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $root 'settings.json')
$script:pass = 0; $script:fail = 0
function Check([string]$what, [bool]$ok, $detail) { if ($ok) { $script:pass++; "PASS  $what" } else { $script:fail++; "FAIL  $what  [$detail]" } }
function WaitHealthy($n, $sec = 30) { $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.Elapsed.TotalSeconds -lt $sec) { if ((Test-GameServerHealth $n).Healthy) { return $true }; Start-Sleep 1 }; $false }
function Inspect($n) { (docker inspect "gsm-$n" | ConvertFrom-Json)[0] }
function Rec($n) { & (Get-Module GameServerManager) { param($x) Get-GsmServerRecord -Name $x } $n }
$n = 'fake1'

"--- version pinning, memory limit"
try { New-GameServer -Name $n -Game fakegame -HostName local | Out-Null; Check 'New without version refused (no LatestUrl)' $false 'no error' }
catch { Check 'New without version refused (no LatestUrl)' ($_.Exception.Message -like '*-GameVersion*') $_.Exception.Message }
$srv = New-GameServer -Name $n -Game fakegame -HostName local -GameVersion 1.0 -MemoryGB 2
Check 'created and running' ($srv.Status -eq 'Running') $srv.Status
Check 'becomes healthy' (WaitHealthy $n) ''
$c = Inspect $n
Check 'VERSION env pinned to 1.0' ($c.Config.Env -contains 'VERSION=1.0') ($c.Config.Env -join ',')
Check 'memory limit = 2 + 1 GB' ($c.HostConfig.Memory -eq 3GB) $c.HostConfig.Memory
Check 'GameVersion in Get-GameServer' ((Get-GameServer $n).GameVersion -eq '1.0') ''
$mode = (Get-Item $root).UnixFileMode
if (-not $IsWindows) { Check 'config folder is owner-only (700)' ([int]$mode -eq 448) "$mode" }

"--- stop while the monitor runs in another process (race)"
$mon = Start-Job { $env:GSM_HOME = $using:env:GSM_HOME; Import-Module $using:modulePath; Set-GsmAuditUser 'scheduler'
    $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.Elapsed.TotalSeconds -lt 20) { Invoke-GameServerMonitor | Out-Null; Start-Sleep -Milliseconds 300 } }
Start-Sleep 2
Stop-GameServer $n
Wait-Job $mon | Out-Null; Receive-Job $mon -ErrorAction SilentlyContinue | Out-Null
Start-Sleep 2
$st = Get-GameServer $n
Check 'stays stopped while monitor ran' ($st.Status -eq 'Stopped') "$($st.Status) exit=$($st.ExitCode)"
Check 'clean exit through StopCommand' ($st.ExitCode -eq 0) $st.ExitCode
$restarts = @(Get-GsmLog -Server $n | Where-Object result -eq 'Restarting')
Check 'monitor did not restart it' ($restarts.Count -eq 0) $restarts.Count

"--- console quit command"
Start-GameServer $n; WaitHealthy $n | Out-Null
Send-GameServerCommand $n 'shutdown' | Out-Null
Start-Sleep 3
$r = @(Invoke-GameServerMonitor | Where-Object Name -eq $n)[0]
Check 'shutdown from console = Stopped, no restart' ($r.Status -eq 'Stopped' -and $r.Action -eq 'None') "$($r.Status)/$($r.Action)"

"--- crash -> automatic restart still works"
Start-GameServer $n; WaitHealthy $n | Out-Null
docker exec "gsm-$n" sh -c 'echo crash >> /tmp/console.in' | Out-Null
Start-Sleep 3
$r = @(Invoke-GameServerMonitor | Where-Object Name -eq $n)[0]
Check 'crash detected and restarted' ($r.Action -eq 'Restart') "$($r.Status)/$($r.Action)"
Check 'healthy again after restart' (WaitHealthy $n) ''
Check 'status Recovered' ((Get-GameServer $n).Status -eq 'Recovered') (Get-GameServer $n).Status

"--- update with backup, and rollback"
$u = Update-GameServer $n -Version 2.0 -Confirm:$false
Check 'updated to 2.0' ($u.GameVersion -eq '2.0' -and (Inspect $n).Config.Env -contains 'VERSION=2.0') $u.GameVersion
Check 'pre-update backup made' (@(Get-GameServerBackup $n | Where-Object Label -eq 'pre-update').Count -eq 1) ''
Check 'running after update' ((Get-GameServer $n).Status -eq 'Running') (Get-GameServer $n).Status
try { Update-GameServer $n -Version broken -Confirm:$false | Out-Null; Check 'broken update throws' $false 'no error' }
catch { Check 'broken update throws with rollback message' ($_.Exception.Message -like '*Teruggezet naar versie 2.0*') $_.Exception.Message }
Check 'back on 2.0 after rollback' ((Rec $n).GameVersion -eq '2.0' -and (Inspect $n).Config.Env -contains 'VERSION=2.0') (Rec $n).GameVersion
Check 'healthy after rollback' (WaitHealthy $n) ''
Check 'Update to same version is a no-op' ((Update-GameServer $n -Version 2.0 -Confirm:$false).GameVersion -eq '2.0') ''

"--- repair: missing container, and pinning an old server from its log"
docker rm -f "gsm-$n" | Out-Null
Check 'status Missing' ((Get-GameServer $n).Status -eq 'Missing') (Get-GameServer $n).Status
$rp = Repair-GameServer $n -Confirm:$false
Check 'repaired and running' ($rp.Status -eq 'Running') $rp.Status
Check 'world kept after repair' ((docker exec "gsm-$n" cat /data/world/level.txt) -eq 'world made by 1.0') (docker exec "gsm-$n" cat /data/world/level.txt)
WaitHealthy $n | Out-Null
$file = Join-Path $root "servers/$n.json"; $j = Get-Content $file | ConvertFrom-Json; $j.GameVersion = $null; $j | ConvertTo-Json -Depth 6 | Set-Content $file
$rp = Repair-GameServer $n -Confirm:$false
Check 'old server: version read from log' ($rp.GameVersion -eq '2.0') $rp.GameVersion

"--- resource check on start"
Stop-GameServer $n
$j = Get-Content $file | ConvertFrom-Json; $j.MemoryGB = 9999; $j | ConvertTo-Json -Depth 6 | Set-Content $file
Start-GameServer $n -ErrorVariable e -ErrorAction SilentlyContinue
Check 'start refused: not enough RAM' ("$e" -like '*Onvoldoende RAM*' -and (Get-GameServer $n).Status -eq 'Stopped') "$e"
$j.MemoryGB = 2; $j | ConvertTo-Json -Depth 6 | Set-Content $file

"--- restore rollback when the backup file is broken"
Start-GameServer $n; WaitHealthy $n | Out-Null
docker run --rm -v gsm-backups:/b alpine:3.20 sh -c "echo garbage > /b/$n/$n-20200101-000000-manual.tar.gz"
try { Restore-GameServer $n -Backup "$n-20200101-000000-manual.tar.gz" -Confirm:$false | Out-Null; Check 'broken restore throws' $false 'no error' }
catch { Check 'broken restore: safety backup put back' ($_.Exception.Message -like '*De wereld van voor de restore is teruggezet*') $_.Exception.Message }
Start-Sleep 3
Check 'world intact after failed restore' ((docker exec "gsm-$n" cat /data/world/level.txt) -eq 'world made by 1.0') ''
Check 'running again after failed restore' ((Get-GameServer $n).Status -eq 'Running') (Get-GameServer $n).Status

"--- remove with an unreachable host"
Add-GsmHost -Name ghost -Address 10.255.255.1 -Transport SSH -User nobody | Out-Null
& (Get-Module GameServerManager) { Save-GsmServerRecord -Record ([ordered]@{ Name = 'onghost'; Game = 'fakegame'; Host = 'ghost'; Container = 'gsm-onghost'; Volume = 'gsm-onghost-data'; Ports = @(); DesiredState = 'Stopped' }) }
$settingsFile = Join-Path $root 'settings.json'; $st2 = Get-Content $settingsFile | ConvertFrom-Json -AsHashtable; $st2.Ssh = @{ Options = @{ ConnectTimeout = '3'; BatchMode = 'yes' } }; $st2 | ConvertTo-Json -Depth 5 | Set-Content $settingsFile
try { Remove-GameServer onghost -Confirm:$false; Check 'remove without -Force fails' $false 'no error' } catch { Check 'remove without -Force fails and suggests -Force' ($_.Exception.Message -like '*-Force*') $_.Exception.Message }
Remove-GameServer onghost -Force -Confirm:$false -WarningAction SilentlyContinue
Check 'removed with -Force' (-not (Rec 'onghost')) ''

"--- login lockout"
Set-GsmWebUser -UserName kainy -Password (ConvertTo-SecureString 'Correct-Horse-1' -AsPlainText -Force)
1..5 | ForEach-Object { Test-GsmWebCredential -UserName kainy -Password (ConvertTo-SecureString 'wrong' -AsPlainText -Force) | Out-Null }
Check 'locked after 5 failures' ((Get-GsmWebLoginLockout -UserName kainy) -gt 0) (Get-GsmWebLoginLockout -UserName kainy)
Check 'right password refused while locked' (-not (Test-GsmWebCredential -UserName kainy -Password (ConvertTo-SecureString 'Correct-Horse-1' -AsPlainText -Force))) ''
Check 'other users not locked' ((Get-GsmWebLoginLockout -UserName other) -eq 0) ''

$null = Get-GsmWebSecret
if (-not $IsWindows) { Check 'web secret 600' ([int](Get-Item (Join-Path $root 'web-secret.txt')).UnixFileMode -eq 384) '' }

"--- whitelist (Minecraft's alternative to a join password)"
$w = 'fakewl'
try { New-GameServer -Name $w -Game fakegame -HostName local -GameVersion 1.0 -Password (ConvertTo-SecureString 'x' -AsPlainText -Force) | Out-Null; Check 'password refused, points to whitelist' $false 'no error' }
catch { Check 'password refused, points to whitelist' ($_.Exception.Message -like '*-Whitelist*') $_.Exception.Message }
New-GameServer -Name $w -Game fakegame -HostName local -GameVersion 1.0 -Whitelist Steve, Alex | Out-Null
$l = Get-GameServerWhitelist $w
Check 'whitelist queued until the server is ready' ($l.Pending.Count -eq 3 -and -not $l.Enabled) "pending=$($l.Pending.Count) enabled=$($l.Enabled)"
WaitHealthy $w | Out-Null
$round = Invoke-GsmScheduledTask
$l = Get-GameServerWhitelist $w
Check 'scheduler applied it: on, Steve and Alex' ($l.Enabled -and ($l.Players -join ',') -eq 'Alex,Steve' -and $l.Pending.Count -eq 0) "enabled=$($l.Enabled) players=$($l.Players -join ',') pending=$($l.Pending.Count) cmds=$($round.Commands)"
Check 'add while running is applied at once' ((Add-GameServerWhitelistPlayer $w -Player Bob).State -eq 'Applied' -and (Get-GameServerWhitelist $w).Players -contains 'Bob') ''
try { Add-GameServerWhitelistPlayer $w -Player ghost | Out-Null; Check 'unknown player gives an error' $false 'no error' }
catch { Check 'unknown player gives an error' ($_.Exception.Message -like '*does not exist*') $_.Exception.Message }
try { Add-GameServerWhitelistPlayer $w -Player 'a b' | Out-Null; Check 'invalid name refused' $false 'no error' }
catch { Check 'invalid name refused' ($_.Exception.Message -like '*Ongeldige spelersnaam*') $_.Exception.Message }
Remove-GameServerWhitelistPlayer $w -Player Steve | Out-Null
Check 'remove works' (-not ((Get-GameServerWhitelist $w).Players -contains 'Steve')) ''
Stop-GameServer $w
Check 'add while stopped is queued' ((Add-GameServerWhitelistPlayer $w -Player Carl).State -eq 'Queued') ''
$l = Get-GameServerWhitelist $w
Check 'list readable while stopped' (($l.Players -join ',') -eq 'Alex,Bob' -and $l.Enabled) "players=$($l.Players -join ',') enabled=$($l.Enabled)"
Start-GameServer $w; WaitHealthy $w | Out-Null
Invoke-GsmScheduledTask | Out-Null
Check 'queued add applied after start, list kept over restart' (((Get-GameServerWhitelist $w).Players -join ',') -eq 'Alex,Bob,Carl') ((Get-GameServerWhitelist $w).Players -join ',')
Disable-GameServerWhitelist $w | Out-Null
Check 'whitelist off' (-not (Get-GameServerWhitelist $w).Enabled) ''
Remove-GameServer $w -RemoveBackups -Confirm:$false

"--- cleanup"
Remove-GameServer $n -RemoveBackups -Confirm:$false
Remove-Item $env:GSM_HOME -Recurse -Force
"RESULT: $script:pass passed, $script:fail failed"
if ($script:fail) { exit 1 }
