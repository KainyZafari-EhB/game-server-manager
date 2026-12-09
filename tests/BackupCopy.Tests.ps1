# Back-ups to another host: the chunked copy (with a fake back-up volume per host in memory),
# Copy-GameServerBackup, Set-GameServerBackup, automatic copies and restoring from the copy.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    Add-GsmHost -Name 'pc2' -Address '10.0.0.7' -Transport SSH -User 'kz' | Out-Null
    $script:HS = InModuleScope GameServerManager { $script:HostScript }
    $script:sha = [Security.Cryptography.SHA256]::Create()
    function Get-Hash { param([byte[]]$Bytes) -join ($script:sha.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') }) }
    function New-Bytes { param([int]$Count) $b = [byte[]]::new($Count); [Random]::new(7).NextBytes($b); , $b }

    # Every host's back-up volume as a hashtable "<server>/<file>" -> bytes.
    function Set-FakeVolumes {
        $script:vol = @{ local = @{}; pc2 = @{} }
        $script:corrupt = $false
        $script:chunkCalls = 0
        Mock Invoke-GsmOnSingleHost -ModuleName GameServerManager -MockWith {
            $kind = $script:HS.Keys | Where-Object { $script:HS[$_].ToString() -eq $ScriptBlock.ToString() }
            $v = $script:vol[$GsmHost.Name]
            $a = $ArgumentList
            switch ($kind) {
                'BackupInfo' {
                    $bytes = $v["$($a[1])/$($a[2])"]
                    if ($null -eq $bytes) { throw "Back-up '$($a[2])' niet gevonden op deze host." }
                    [pscustomobject]@{ SizeBytes = [long]$bytes.Length; Sha256 = (Get-Hash $bytes) }
                }
                'BackupReadChunk' {
                    $script:chunkCalls++
                    $bytes = $v["$($a[1])/$($a[2])"]; $size = $a[4] * 1MB; $start = $a[3] * $size
                    [Convert]::ToBase64String($bytes, $start, [math]::Min($size, $bytes.Length - $start))
                }
                'BackupWriteChunk' {
                    $key = "$($a[1])/$($a[2]).part"
                    $data = [Convert]::FromBase64String($a[3])
                    if ($script:corrupt) { $data[0] = $data[0] -bxor 1 }
                    $v[$key] = if ($a[4]) { $data } else { [byte[]]($v[$key] + $data) }
                }
                'BackupCommit' {
                    $key = "$($a[1])/$($a[2]).part"
                    $ok = (Get-Hash $v[$key]) -eq $a[3]
                    if ($ok) { $v["$($a[1])/$($a[2])"] = $v[$key] }
                    $v.Remove($key)
                    if (-not $ok) { throw 'De kopie is beschadigd (controlegetal klopt niet) en is verwijderd.' }
                }
                'BackupCreate' { $v["$($a[2])/$($a[3])"] = New-Bytes 300; 300 }
                'BackupList' {
                    foreach ($k in @($v.Keys)) { if ($k -like "$($a[1])/*.tar.gz") { "$($k.Split('/')[1]) $($v[$k].Length)" } }
                }
                'BackupDelete' {
                    foreach ($k in @($v.Keys)) { if ($k -like "$($a[1])/*" -and ($a[3] -or $k.Split('/')[1] -in $a[2])) { $v.Remove($k) } }
                }
                default { throw "onverwacht hostscript $kind" }
            }
        }
    }
    function Save-TestServer {
        param([string]$CopyTo)
        InModuleScope GameServerManager -Parameters @{ CopyTo = $CopyTo } {
            Save-GsmServerRecord -Record ([ordered]@{ Name = 'mc'; Game = 'minecraft-java'; Host = 'local'; Container = 'gsm-mc'; Volume = 'gsm-mc-data'
                DesiredState = 'Running'; MemoryGB = 3; Ports = @(); Backup = [ordered]@{ IntervalMinutes = 60; Retention = 2; CopyToHost = $CopyTo } })
        }
    }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Copy-GsmBackupFile' {
    BeforeEach { Set-FakeVolumes }
    It 'copies in chunks and the copy is byte for byte the same' {
        $bytes = New-Bytes 2621440   # 2.5 MiB: three chunks of 1 MiB
        $vol.local['mc/mc-20261209-100000-manual.tar.gz'] = $bytes
        $info = InModuleScope GameServerManager { Copy-GsmBackupFile -Server 'mc' -FileName 'mc-20261209-100000-manual.tar.gz' -FromHost 'local' -ToHost 'pc2' -ChunkMB 1 }
        $chunkCalls | Should -Be 3
        $info.SizeBytes | Should -Be 2621440
        Get-Hash $vol.pc2['mc/mc-20261209-100000-manual.tar.gz'] | Should -Be (Get-Hash $bytes)
        $vol.pc2.Keys | Should -Not -Contain 'mc/mc-20261209-100000-manual.tar.gz.part'
    }
    It 'throws away a damaged copy' {
        $vol.local['mc/mc-20261209-100000-manual.tar.gz'] = New-Bytes 1000
        $script:corrupt = $true
        { InModuleScope GameServerManager { Copy-GsmBackupFile -Server 'mc' -FileName 'mc-20261209-100000-manual.tar.gz' -FromHost 'local' -ToHost 'pc2' } } | Should -Throw '*beschadigd*'
        $vol.pc2.Count | Should -Be 0
    }
    It 'refuses odd names and the same host' {
        { InModuleScope GameServerManager { Copy-GsmBackupFile -Server 'mc' -FileName '../etc/passwd' -FromHost 'local' -ToHost 'pc2' } } | Should -Throw '*Ongeldige*'
        { InModuleScope GameServerManager { Copy-GsmBackupFile -Server 'mc' -FileName 'mc-20261209-100000-manual.tar.gz' -FromHost 'pc2' -ToHost 'pc2' } } | Should -Throw '*dezelfde host*'
    }
}

Describe 'Copy-GameServerBackup' {
    BeforeEach {
        Set-FakeVolumes
        Save-TestServer
        foreach ($t in '100000', '110000', '120000') { $vol.local["mc/mc-20261209-$t-scheduled.tar.gz"] = New-Bytes 100 }
    }
    It 'copies the newest back-up by default and logs it' {
        $c = Copy-GameServerBackup -Name 'mc' -DestinationHost 'pc2' -Confirm:$false
        $c.Name | Should -Be 'mc-20261209-120000-scheduled.tar.gz'
        (Get-GameServerBackup -Name 'mc' -HostName 'pc2').Host | Should -Be 'pc2'
        (Get-GsmLog -Server 'mc' | Where-Object action -eq 'CopyBackup' | Select-Object -First 1).result | Should -Be 'Success'
    }
    It 'keeps only the server''s retention on the destination' {
        foreach ($b in Get-GameServerBackup -Name 'mc') { Copy-GameServerBackup -Name 'mc' -DestinationHost 'pc2' -Backup $b.Name -Confirm:$false | Out-Null }
        (Get-GameServerBackup -Name 'mc' -HostName 'pc2').Name | Should -Be @('mc-20261209-120000-scheduled.tar.gz', 'mc-20261209-110000-scheduled.tar.gz')
    }
    It 'refuses the server''s own host, an unknown host and an unknown back-up' {
        { Copy-GameServerBackup -Name 'mc' -DestinationHost 'local' -Confirm:$false } | Should -Throw '*andere host*'
        { Copy-GameServerBackup -Name 'mc' -DestinationHost 'nergens' -Confirm:$false } | Should -Throw
        { Copy-GameServerBackup -Name 'mc' -DestinationHost 'pc2' -Backup 'mc-20200101-000000-manual.tar.gz' -Confirm:$false } | Should -Throw '*bestaat niet*'
    }
    It 'logs an error when the copy fails' {
        $script:corrupt = $true
        { Copy-GameServerBackup -Name 'mc' -DestinationHost 'pc2' -Confirm:$false } | Should -Throw
        (Get-GsmLog -Server 'mc' | Where-Object action -eq 'CopyBackup' | Select-Object -First 1).level | Should -Be 'ERROR'
    }
}

Describe 'Set-GameServerBackup' {
    BeforeEach { Save-TestServer }
    It 'sets and clears the copy host, keeping the other settings' {
        (Set-GameServerBackup -Name 'mc' -CopyToHost 'pc2' -Confirm:$false).CopyToHost | Should -Be 'pc2'
        (InModuleScope GameServerManager { Get-GsmServerRecord -Name 'mc' }).Backup.CopyToHost | Should -Be 'pc2'
        $b = Set-GameServerBackup -Name 'mc' -CopyToHost '' -Retention 5 -Confirm:$false
        $b.CopyToHost | Should -BeNullOrEmpty
        $b.Retention | Should -Be 5
        $b.IntervalMinutes | Should -Be 60
    }
    It 'refuses the server''s own host and unknown hosts' {
        { Set-GameServerBackup -Name 'mc' -CopyToHost 'local' -Confirm:$false } | Should -Throw '*andere host*'
        { Set-GameServerBackup -Name 'mc' -CopyToHost 'nergens' -Confirm:$false } | Should -Throw
    }
}

Describe 'Automatic copy and restoring from the copy' {
    BeforeEach { Set-FakeVolumes; Save-TestServer -CopyTo 'pc2' }
    It 'Backup-GameServer also puts a copy on the copy host' {
        Mock Invoke-GsmConsoleCommand -ModuleName GameServerManager -MockWith { }
        $b = Backup-GameServer -Name 'mc' -Confirm:$false
        (Get-GameServerBackup -Name 'mc' -HostName 'pc2').Name | Should -Be $b.Name
    }
    It 'a failed copy does not fail the back-up itself' {
        Mock Invoke-GsmConsoleCommand -ModuleName GameServerManager -MockWith { }
        $script:corrupt = $true
        (Backup-GameServer -Name 'mc' -Confirm:$false) | Should -Not -BeNullOrEmpty
        (Get-GameServerBackup -Name 'mc' -HostName 'pc2') | Should -BeNullOrEmpty
    }
    It 'a safety back-up (-NoPrune) is not copied' {
        Mock Invoke-GsmConsoleCommand -ModuleName GameServerManager -MockWith { }
        Backup-GameServer -Name 'mc' -Label 'pre-restore' -NoPrune -Confirm:$false | Out-Null
        (Get-GameServerBackup -Name 'mc' -HostName 'pc2') | Should -BeNullOrEmpty
    }
    It 'Restore-GameServer -FromHost fetches the copy back first' {
        $vol.pc2['mc/mc-20261209-100000-scheduled.tar.gz'] = New-Bytes 500
        Mock Backup-GameServer -ModuleName GameServerManager -MockWith { }
        Mock Invoke-GsmServerAction -ModuleName GameServerManager -MockWith { }
        Mock Get-GameServer -ModuleName GameServerManager -MockWith { [pscustomobject]@{ Name = 'mc'; Status = 'Stopped' } }
        $null = try { Restore-GameServer -Name 'mc' -Backup 'mc-20261209-100000-scheduled.tar.gz' -FromHost 'pc2' -NoSafetyBackup -Confirm:$false } catch { }
        $vol.local.Keys | Should -Contain 'mc/mc-20261209-100000-scheduled.tar.gz'
        (Get-GsmLog -Server 'mc' | Where-Object action -eq 'CopyBackup' | Select-Object -First 1).message | Should -BeLike '*teruggehaald*'
    }
    It 'Restore-GameServer -FromHost refuses a back-up that is not there' {
        { Restore-GameServer -Name 'mc' -Backup 'mc-20261209-100000-scheduled.tar.gz' -FromHost 'pc2' -Confirm:$false } | Should -Throw '*bestaat niet op host*'
    }
}
