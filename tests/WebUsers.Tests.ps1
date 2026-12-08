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

Describe 'Web user storage and hashing helpers' {
    It 'Get-GsmPasswordHash is standard PBKDF2-HMAC-SHA256 (published test vector)' {
        $hex = InModuleScope GameServerManager {
            $h = Get-GsmPasswordHash -Password (ConvertTo-SecureString 'password' -AsPlainText -Force) -Salt ([Text.Encoding]::ASCII.GetBytes('salt')) -Iterations 1
            -join ($h | ForEach-Object { $_.ToString('x2') })
        }
        $hex | Should -Be '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b'
    }

    It 'Get-GsmPasswordHash gives a different hash for a different salt' {
        InModuleScope GameServerManager {
            $pw = ConvertTo-SecureString 'Hetzelfde-1' -AsPlainText -Force
            $a = Get-GsmPasswordHash -Password $pw -Salt ([byte[]](1..16)) -Iterations 10
            $b = Get-GsmPasswordHash -Password $pw -Salt ([byte[]](2..17)) -Iterations 10
            Test-GsmBytesEqual $a $b | Should -BeFalse
            $a.Length | Should -Be 32
        }
    }

    It 'Test-GsmBytesEqual compares every byte and the length' {
        InModuleScope GameServerManager {
            Test-GsmBytesEqual ([byte[]](1, 2, 3)) ([byte[]](1, 2, 3)) | Should -BeTrue
            Test-GsmBytesEqual ([byte[]](1, 2, 3)) ([byte[]](1, 2, 4)) | Should -BeFalse
            Test-GsmBytesEqual ([byte[]](9, 2, 3)) ([byte[]](1, 2, 3)) | Should -BeFalse
            Test-GsmBytesEqual ([byte[]](1, 2)) ([byte[]](1, 2, 3)) | Should -BeFalse
            Test-GsmBytesEqual ([byte[]]@()) ([byte[]]@()) | Should -BeTrue
        }
    }

    It 'the user store reads nothing when there is no file, and saves and reads back' {
        InModuleScope GameServerManager {
            Remove-Item (Get-GsmPath -Name Users) -ErrorAction SilentlyContinue
            @(Get-GsmWebUserStore).Count | Should -Be 0
            Save-GsmWebUserStore -Users @([pscustomobject]@{ UserName = 'a'; Hash = 'h' }, [pscustomobject]@{ UserName = 'b'; Hash = 'i' })
            $u = @(Get-GsmWebUserStore)
            $u.Count | Should -Be 2
            $u[1].UserName | Should -Be 'b'
            Test-Path "$(Get-GsmPath -Name Users).tmp" | Should -BeFalse   # written via a temp file, then moved
        }
    }

    It 'the stored file never contains the password itself' {
        Set-GsmWebUser -UserName 'geheim' -Password (ConvertTo-SecureString 'Zeer-Geheim-Wachtwoord-9' -AsPlainText -Force)
        $raw = InModuleScope GameServerManager { Get-Content (Get-GsmPath -Name Users) -Raw }
        $raw | Should -Not -BeLike '*Zeer-Geheim-Wachtwoord-9*'
    }
}
