BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    $script:HS = InModuleScope GameServerManager { $script:HostScript }

    function Get-HostScriptKind { param($ScriptBlock) $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() } }

    # Fake host with an in-memory backup volume.
    function Set-FakeBackupHost {
        param([string[]]$Existing = @(), [switch]$FailBackup, [switch]$NotRunning)
        $script:Fake = @{ Files = [System.Collections.Generic.List[string]]::new([string[]]$Existing); Calls = [System.Collections.Generic.List[string]]::new(); Fail = [bool]$FailBackup; NotRunning = [bool]$NotRunning
            SaveAnswer = $null; ConfirmLater = $false }
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $kind = Get-HostScriptKind $ScriptBlock
            switch ($kind) {
                'ExecCommand' {
                    if ($script:Fake.NotRunning) { throw 'container is not running' }
                    $script:Fake.Calls.Add("exec:$($ArgumentList[2])")
                    $script:Fake.SaveAnswer
                }
                'LogMatch' {
                    $script:Fake.Calls.Add('logmatch')
                    if ($script:Fake.ConfirmLater) { 'Successfully saved the game' }
                }
                'BackupCreate' {
                    $script:Fake.Calls.Add("create:$($ArgumentList[3])")
                    if ($script:Fake.Fail) { throw 'disk full' }
                    $script:Fake.Files.Add($ArgumentList[3]); 1048576
                }
                'BackupList' { $script:Fake.Files | ForEach-Object { "$_ 1048576" } }
                'BackupDelete' { foreach ($f in $ArgumentList[2]) { $script:Fake.Calls.Add("delete:$f"); [void]$script:Fake.Files.Remove($f) } }
                'Health' { [pscustomobject]@{ Exists = $true; Running = -not $script:Fake.NotRunning; Ready = $true; ExitCode = 0 } }
                'BackupRestore' { $script:Fake.Calls.Add("restore:$($ArgumentList[3])") }
                default { throw "unexpected host script $kind" }
            }
        }
        Mock Invoke-GsmOnHost -ModuleName GameServerManager -MockWith {
            foreach ($h in $GsmHost) {
                $kind = Get-HostScriptKind $ScriptBlock
                $out = $null
                if ($kind -eq 'ContainerState') {
                    $out = [pscustomobject]@{ Server = 'mc'; Container = 'gsm-mc'; Running = -not $script:Fake.NotRunning; ExitCode = 0; StartedAt = 'x' }
                }
                else { $script:Fake.Calls.Add("hostaction:$kind") }
                [pscustomobject]@{ Host = $h.Name; Success = $true; Output = $out; Error = $null }
            }
        }
    }

    function Reset-Record {
        param([int]$Retention = 3)
        InModuleScope GameServerManager -Parameters @{ R = $Retention } {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; Volume = 'gsm-mc-data'; Ports = @()
                DesiredState = 'Running'; Backup = @{ IntervalMinutes = 60; Retention = $R } })
        }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Backup helpers' {
    It 'builds and recognises backup file names' {
        InModuleScope GameServerManager {
            $n = Get-GsmBackupFileName -Server 'my-server' -Label 'manual' -Now ([datetime]'2026-11-16 17:05:09')
            $n | Should -Be 'my-server-20261116-170509-manual.tar.gz'
            Test-GsmBackupFileName $n | Should -BeTrue
            Test-GsmBackupFileName '../../etc/passwd' | Should -BeFalse
            Test-GsmBackupFileName 'x-20261116-170509-a;rm.tar.gz' | Should -BeFalse
        }
    }

    It 'parses a listing newest first and ignores other servers and junk' {
        $list = InModuleScope GameServerManager {
            ConvertFrom-GsmBackupListing -Server 'mc' -Lines @(
                'mc-20261101-100000-manual.tar.gz 2097152'
                'mc-20261102-100000-scheduled.tar.gz 1048576'
                'mc-2-20261103-100000-manual.tar.gz 10'
                'Unable to find image alpine:3.20 locally'
            )
        }
        $list.Count | Should -Be 2
        $list[0].Label | Should -Be 'scheduled'
        $list[1].SizeMB | Should -Be 2
    }

    It 'does not show a small back-up as 0 MB (a fresh Unturned world is about 17 KB)' {
        $list = InModuleScope GameServerManager { ConvertFrom-GsmBackupListing -Server 'ut' -Lines @('ut-20261101-100000-manual.tar.gz 17834') }
        $list[0].SizeMB | Should -Be 0.02
    }

    It 'keeps the newest N backups' {
        $prune = InModuleScope GameServerManager {
            $b = ConvertFrom-GsmBackupListing -Server 'mc' -Lines @(
                'mc-20261101-100000.tar.gz 1', 'mc-20261102-100000.tar.gz 1', 'mc-20261103-100000.tar.gz 1', 'mc-20261104-100000.tar.gz 1')
            Select-GsmBackupToPrune -Backups $b -Retention 2
        }
        $prune.Name | Should -Be @('mc-20261102-100000.tar.gz', 'mc-20261101-100000.tar.gz')
    }

    It 'rejects a profile with an unsafe backup path' {
        InModuleScope GameServerManager {
            $p = @{ Id = 'x'; DisplayName = 'x'; Image = 'x'; DataPath = '/d'; ReadyPattern = 'r'
                    Ports = @(@{ Name = 'g'; ContainerPort = 1; Protocol = 'tcp'; DefaultHostPort = 1 })
                    MinResources = @{ MemoryGB = 1; CpuCores = 1; DiskGB = 1 }; BackupPaths = @('../etc', 'a;rm') }
            (Test-GsmGameProfile -GameProfile $p).Count | Should -Be 2
        }
    }
}

Describe 'Backup-GameServer' {
    BeforeEach { Reset-Record }

    It 'pauses saving around the backup of a running Minecraft server' {
        Set-FakeBackupHost
        $b = Backup-GameServer -Name 'mc'
        $b.Label | Should -Be 'manual'
        $calls = @($script:Fake.Calls)
        $calls[0] | Should -Be 'exec:save-off'
        $calls[1] | Should -Be 'exec:save-all flush'
        $calls[2] | Should -BeLike 'create:mc-*-manual.tar.gz'
        $calls[3] | Should -Be 'exec:save-on'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).LastBackup.Result | Should -Be 'Success'
    }

    It 'still backs up a stopped server (without pausing)' {
        Set-FakeBackupHost -NotRunning
        Backup-GameServer -Name 'mc' | Out-Null
        @($script:Fake.Calls) | Where-Object { $_ -like 'exec:*' } | Should -BeNullOrEmpty
        @($script:Fake.Calls) | Where-Object { $_ -like 'create:*' } | Should -HaveCount 1
    }

    It 'turns saving back on and records the failure when the backup fails' {
        Set-FakeBackupHost -FailBackup
        { Backup-GameServer -Name 'mc' } | Should -Throw '*disk full*'
        @($script:Fake.Calls)[-1] | Should -Be 'exec:save-on'
        $rec = InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }
        $rec.LastBackup.Result | Should -Be 'Failed'
        (Get-GsmLog -Server 'mc' -Level ERROR | Select-Object -First 1).action | Should -Be 'Backup'
    }

    It 'deletes the oldest backups beyond the retention' {
        Reset-Record -Retention 2
        Set-FakeBackupHost -Existing 'mc-20200101-000000-manual.tar.gz', 'mc-20200102-000000-manual.tar.gz'
        Backup-GameServer -Name 'mc' | Out-Null
        @($script:Fake.Calls) | Should -Contain 'delete:mc-20200101-000000-manual.tar.gz'
        $script:Fake.Files.Count | Should -Be 2
    }

    It 'does not prune with -NoPrune' {
        Reset-Record -Retention 1
        Set-FakeBackupHost -Existing 'mc-20200101-000000-manual.tar.gz'
        Backup-GameServer -Name 'mc' -NoPrune | Out-Null
        $script:Fake.Files.Count | Should -Be 2
    }
}

Describe 'Restore-GameServer' {
    BeforeEach { Reset-Record -Retention 1 }

    It 'stops, makes a safety backup, restores and starts again' {
        Set-FakeBackupHost -Existing 'mc-20200101-000000-manual.tar.gz'
        Restore-GameServer -Name 'mc' -Backup 'mc-20200101-000000-manual.tar.gz' -Confirm:$false | Out-Null
        $calls = @($script:Fake.Calls)
        $stop = [array]::IndexOf($calls, 'hostaction:StopContainer')
        $safety = [array]::FindIndex($calls, [Predicate[string]] { param($c) $c -like 'create:*pre-restore*' })
        $restore = [array]::IndexOf($calls, 'restore:mc-20200101-000000-manual.tar.gz')
        $start = [array]::IndexOf($calls, 'hostaction:StartContainer')
        $stop | Should -BeLessThan $safety
        $safety | Should -BeLessThan $restore
        $restore | Should -BeLessThan $start
        # retention 1 must not delete the backup we are restoring
        $script:Fake.Files | Should -Contain 'mc-20200101-000000-manual.tar.gz'
    }

    It 'refuses a backup that does not exist' {
        Set-FakeBackupHost
        { Restore-GameServer -Name 'mc' -Backup 'mc-20200101-000000-manual.tar.gz' -Confirm:$false } | Should -Throw '*bestaat niet*'
        @($script:Fake.Calls) | Where-Object { $_ -like 'restore:*' } | Should -BeNullOrEmpty
    }

    It 'refuses an invalid backup name' {
        Set-FakeBackupHost
        { Restore-GameServer -Name 'mc' -Backup '../x' -Confirm:$false } | Should -Throw '*Ongeldige back-upnaam*'
    }
}


Describe 'Backup of a game that cannot pause saving (Unturned)' {
    BeforeEach {
        InModuleScope GameServerManager {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'ut'; Game = 'unturned'; Host = 'local'; Container = 'gsm-ut'; Volume = 'gsm-ut-data'; Ports = @()
                DesiredState = 'Running'; Backup = @{ IntervalMinutes = 60; Retention = 3 } })
        }
        Set-FakeBackupHost
        Mock Start-Sleep -ModuleName GameServerManager -MockWith { }
    }

    It 'saves first and copies only after the game confirms the save' {
        $script:Fake.SaveAnswer = 'Successfully saved the game.'
        Backup-GameServer -Name 'ut' | Out-Null
        $calls = @($script:Fake.Calls)
        $calls[0] | Should -Be 'exec:save'
        $calls | Where-Object { $_ -like 'create:*' } | Should -Not -BeNullOrEmpty
        $calls | Should -Not -Contain 'logmatch'
    }

    It 'waits for a confirmation that comes a moment later' {
        $script:Fake.ConfirmLater = $true
        Backup-GameServer -Name 'ut' | Out-Null
        $calls = @($script:Fake.Calls)
        [array]::IndexOf($calls, 'logmatch') | Should -BeLessThan ([array]::IndexOf($calls, ($calls | Where-Object { $_ -like 'create:*' })))
    }

    It 'still makes the backup, with a warning, when no confirmation comes' {
        Mock Invoke-GsmConfirmedSave -ModuleName GameServerManager -MockWith { $false }
        Backup-GameServer -Name 'ut' -WarningAction SilentlyContinue | Out-Null
        $script:Fake.Calls | Where-Object { $_ -like 'create:*' } | Should -Not -BeNullOrEmpty
        (Get-GsmLog -Server 'ut' -Level WARNING | Select-Object -First 1).result | Should -Be 'Unconfirmed'
    }

    It 'backs up a stopped server without trying to save' {
        Set-FakeBackupHost -NotRunning
        Backup-GameServer -Name 'ut' | Out-Null
        $script:Fake.Calls | Where-Object { $_ -like 'create:*' } | Should -Not -BeNullOrEmpty
    }

    It 'gives up waiting after the timeout' {
        InModuleScope GameServerManager {
            $rec = Get-GsmServerRecord -Name 'ut'
            Invoke-GsmConfirmedSave -Record $rec -GameProfile (Get-GameProfile -Id 'unturned') -TimeoutSeconds 0 | Should -BeFalse
        }
    }
}
