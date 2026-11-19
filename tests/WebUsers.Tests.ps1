BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelper.ps1')
    Initialize-GsmTestEnvironment
    function S([string]$s) { ConvertTo-SecureString $s -AsPlainText -Force }
}
AfterAll { Clear-GsmTestEnvironment }

Describe 'Web users' {
    It 'accepts the right password and rejects a wrong one' {
        Set-GsmWebUser -UserName 'kainy' -Password (S 'Correct-Horse-1')
        Test-GsmWebCredential -UserName 'kainy' -Password (S 'Correct-Horse-1') | Should -BeTrue
        Test-GsmWebCredential -UserName 'kainy' -Password (S 'wrong-password') | Should -BeFalse
        Test-GsmWebCredential -UserName 'nobody' -Password (S 'Correct-Horse-1') | Should -BeFalse
    }
    It 'never stores the password itself' {
        Get-Content (Join-Path $env:GSM_HOME 'users.json') -Raw | Should -Not -Match 'Correct-Horse-1'
    }
    It 'logs successful and failed logins' {
        Test-GsmWebCredential -UserName 'kainy' -Password (S 'Correct-Horse-1') | Out-Null
        (Get-GsmLog | Where-Object { $_.action -eq 'Login' -and $_.result -eq 'Success' }) | Should -Not -BeNullOrEmpty
        Test-GsmWebCredential -UserName 'kainy' -Password (S 'nope-nope') | Out-Null
        (Get-GsmLog | Where-Object action -eq 'Login' | Select-Object -First 1).result | Should -Be 'Failed'
    }
    It 'records the person logging in as the audit user, not the previous one' {
        Set-GsmAuditUser -UserName 'someone-else'
        Test-GsmWebCredential -UserName 'kainy' -Password (S 'Correct-Horse-1') | Out-Null
        (Get-GsmLog | Where-Object action -eq 'Login' | Select-Object -First 1).user | Should -Be 'kainy'
        InModuleScope GameServerManager { Get-GsmAuditUser } | Should -Be 'someone-else'
        Set-GsmAuditUser -UserName ''
    }
    It 'changes a password' {
        Set-GsmWebUser -UserName 'kainy' -Password (S 'New-Password-2')
        Test-GsmWebCredential -UserName 'kainy' -Password (S 'Correct-Horse-1') | Should -BeFalse
        Test-GsmWebCredential -UserName 'kainy' -Password (S 'New-Password-2') | Should -BeTrue
        @(Get-GsmWebUser).Count | Should -Be 1
    }
    It 'refuses short passwords' {
        { Set-GsmWebUser -UserName 'x1' -Password (S 'short') } | Should -Throw '*minstens 8*'
    }
    It 'removes a user' {
        Remove-GsmWebUser -UserName 'kainy' -Confirm:$false
        Test-GsmWebCredential -UserName 'kainy' -Password (S 'New-Password-2') | Should -BeFalse
    }
}

Describe 'Login lockout' {
    It 'locks a user name after 5 failed logins, even for the right password' {
        Set-GsmWebUser -UserName 'lockme' -Password (S 'Right-Password-1')
        1..5 | ForEach-Object { Test-GsmWebCredential -UserName 'lockme' -Password (S 'wrong-wrong') | Out-Null }
        Get-GsmWebLoginLockout -UserName 'lockme' | Should -BeGreaterThan 0
        Test-GsmWebCredential -UserName 'lockme' -Password (S 'Right-Password-1') | Should -BeFalse
        (Get-GsmLog | Where-Object action -eq 'Login' | Select-Object -First 1).result | Should -Be 'Locked'
    }
    It 'does not lock other user names' {
        Get-GsmWebLoginLockout -UserName 'kainy' | Should -Be 0
    }
    It 'forgets earlier failures after a good login' {
        Set-GsmWebUser -UserName 'oops' -Password (S 'Right-Password-2')
        1..4 | ForEach-Object { Test-GsmWebCredential -UserName 'oops' -Password (S 'typo-typo') | Out-Null }
        Test-GsmWebCredential -UserName 'oops' -Password (S 'Right-Password-2') | Should -BeTrue
        Test-GsmWebCredential -UserName 'oops' -Password (S 'typo-typo') | Out-Null
        Get-GsmWebLoginLockout -UserName 'oops' | Should -Be 0
    }
    It 'unlocks after the lockout time (pure rule)' {
        InModuleScope GameServerManager {
            $now = Get-Date '2026-01-01T12:00:00'
            $five = 1..5 | ForEach-Object { $now.AddMinutes(-$_) }
            Get-GsmLoginLockoutMinutes -Failures $five -MaxAttempts 5 -LockoutMinutes 15 -Now $now | Should -Be 14
            Get-GsmLoginLockoutMinutes -Failures $five -MaxAttempts 5 -LockoutMinutes 15 -Now $now.AddMinutes(15) | Should -Be 0
            Get-GsmLoginLockoutMinutes -Failures $five[0..3] -MaxAttempts 5 -LockoutMinutes 15 -Now $now | Should -Be 0
        }
    }
}

Describe 'Web session secret' {
    It 'is made once and kept' {
        $a = Get-GsmWebSecret
        $a.Length | Should -BeGreaterThan 40
        Get-GsmWebSecret | Should -Be $a
    }
    It 'is readable by the owner only (Linux/macOS)' -Skip:$IsWindows {
        $null = Get-GsmWebSecret
        [int](Get-Item (Join-Path $env:GSM_HOME 'web-secret.txt')).UnixFileMode | Should -Be 384   # 0600
        [int](Get-Item $env:GSM_HOME).UnixFileMode | Should -Be 448                                 # 0700
    }
}
