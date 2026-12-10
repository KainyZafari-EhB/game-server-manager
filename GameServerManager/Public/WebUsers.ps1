# Users for the web interface, stored in <config>/users.json (outside the repository).
# Passwords are never stored: only a salted PBKDF2-SHA256 hash.

$script:PasswordIterations = 210000
# Hashed against for unknown user names, so a login attempt takes as long whether or not the user
# exists (otherwise the response time tells an attacker which user names are real).
$script:DummySalt = [System.Security.Cryptography.RandomNumberGenerator]::GetBytes(16)

function Get-GsmWebUserStore {
    $file = Get-GsmPath -Name Users
    if (-not (Test-Path $file)) { return @() }
    @(Get-Content -Path $file -Raw | ConvertFrom-Json)
}

function Save-GsmWebUserStore {
    param([object[]]$Users = @())
    $file = Get-GsmPath -Name Users
    ConvertTo-Json -InputObject @($Users) -Depth 3 | Set-Content -Path "$file.tmp" -Encoding utf8
    Move-Item -Path "$file.tmp" -Destination $file -Force
}

function Get-GsmPasswordHash {
    param([Parameter(Mandatory)][securestring]$Password, [Parameter(Mandatory)][byte[]]$Salt, [int]$Iterations = $script:PasswordIterations)
    $plain = [System.Net.NetworkCredential]::new('', $Password).Password
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($plain)
    try {
        [System.Security.Cryptography.Rfc2898DeriveBytes]::Pbkdf2($bytes, $Salt, $Iterations, [System.Security.Cryptography.HashAlgorithmName]::SHA256, 32)
    }
    finally { [Array]::Clear($bytes, 0, $bytes.Length) }
}

function Test-GsmBytesEqual {
    # Constant-time comparison: always looks at every byte, so timing reveals nothing.
    param([byte[]]$A, [byte[]]$B)
    if ($A.Length -ne $B.Length) { return $false }
    $diff = 0
    for ($i = 0; $i -lt $A.Length; $i++) { $diff = $diff -bor ($A[$i] -bxor $B[$i]) }
    $diff -eq 0
}

function Set-GsmWebUser {
    <#
    .SYNOPSIS
        Creates a web interface user or changes its password.
    .EXAMPLE
        Set-GsmWebUser -UserName kainy -Password (Read-Host -AsSecureString 'Wachtwoord')
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]{2,32}$')][string]$UserName,
        [Parameter(Mandatory)][securestring]$Password
    )
    if ([System.Net.NetworkCredential]::new('', $Password).Password.Length -lt 8) {
        throw 'Wachtwoord moet minstens 8 tekens lang zijn.'
    }
    if (-not $PSCmdlet.ShouldProcess($UserName, 'Webgebruiker instellen')) { return }
    $salt = [System.Security.Cryptography.RandomNumberGenerator]::GetBytes(16)
    $entry = [pscustomobject]@{
        UserName   = $UserName
        Salt       = [Convert]::ToBase64String($salt)
        Hash       = [Convert]::ToBase64String((Get-GsmPasswordHash -Password $Password -Salt $salt))
        Iterations = $script:PasswordIterations
        ChangedAt  = (Get-Date).ToString('o')
    }
    $users = @(Get-GsmWebUserStore | Where-Object UserName -ne $UserName) + $entry
    Save-GsmWebUserStore -Users $users
    Write-GsmLog -Message "Webgebruiker '$UserName' ingesteld" -Action 'SetWebUser' -Result 'Success'
}

function Get-GsmWebUser {
    <#
    .SYNOPSIS
        Lists the web interface users (names only).
    #>
    [CmdletBinding()]
    param()
    Get-GsmWebUserStore | ForEach-Object { [pscustomobject]@{ UserName = $_.UserName; ChangedAt = $_.ChangedAt } }
}

function Remove-GsmWebUser {
    <#
    .SYNOPSIS
        Removes a user of the web interface (asks for confirmation).
    .EXAMPLE
        Remove-GsmWebUser -UserName tester
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory)][string]$UserName)
    $users = @(Get-GsmWebUserStore)
    if ($UserName -notin @($users | ForEach-Object UserName)) { throw "Webgebruiker '$UserName' bestaat niet." }
    if ($PSCmdlet.ShouldProcess($UserName, 'Webgebruiker verwijderen')) {
        Save-GsmWebUserStore -Users @($users | Where-Object UserName -ne $UserName)
        Write-GsmLog -Message "Webgebruiker '$UserName' verwijderd" -Action 'RemoveWebUser' -Result 'Success'
    }
}

function Test-GsmWebCredential {
    <#
    .SYNOPSIS
        True when user name and password match (constant-time comparison). Logs every login attempt.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$UserName, [securestring]$Password)
    $user = Get-GsmWebUserStore | Where-Object UserName -eq $UserName | Select-Object -First 1
    $ok = $false
    if ($user -and $Password) {
        $hash = Get-GsmPasswordHash -Password $Password -Salt ([Convert]::FromBase64String($user.Salt)) -Iterations $user.Iterations
        $ok = Test-GsmBytesEqual -A $hash -B ([Convert]::FromBase64String($user.Hash))
    }
    elseif ($Password) {
        $null = Get-GsmPasswordHash -Password $Password -Salt $script:DummySalt
    }
    # Record the person who tried to log in (not whoever used this runspace before).
    $previous = $script:GsmContext.AuditUser
    $script:GsmContext.AuditUser = $UserName
    try {
        if ($ok) {
            Write-GsmLog -Message "Aangemeld als '$UserName'" -Action 'Login' -Result 'Success'
        }
        else {
            Write-GsmLog -Level WARNING -Message "Mislukte aanmelding voor '$UserName'" -Action 'Login' -Result 'Failed' -WarningAction SilentlyContinue
        }
    }
    finally { $script:GsmContext.AuditUser = $previous }
    $ok
}
