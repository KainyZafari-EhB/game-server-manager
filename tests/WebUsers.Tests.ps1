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
