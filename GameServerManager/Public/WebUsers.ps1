# Users for the web interface, stored in <config>/users.json (outside the repository).
# Passwords are never stored: only a salted PBKDF2-SHA256 hash.

$script:PasswordIterations = 210000

function Get-GsmWebUserStore {
    $file = Get-GsmPath -Name Users
    if (-not (Test-Path $file)) { return @() }
    @(Get-Content -Path $file -Raw | ConvertFrom-Json)
}

function Save-GsmWebUserStore {
    param([object[]]$Users = @())
    $file = Get-GsmPath -Name Users
    ConvertTo-Json -InputObject @($Users) -Depth 3 | Set-Content -Path "$file.tmp" -Encoding utf8
    Protect-GsmFile -Path "$file.tmp"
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
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory)][string]$UserName)
    $users = @(Get-GsmWebUserStore)
    if ($UserName -notin @($users | ForEach-Object UserName)) { throw "Webgebruiker '$UserName' bestaat niet." }
    if ($PSCmdlet.ShouldProcess($UserName, 'Webgebruiker verwijderen')) {
        Save-GsmWebUserStore -Users @($users | Where-Object UserName -ne $UserName)
        Write-GsmLog -Message "Webgebruiker '$UserName' verwijderd" -Action 'RemoveWebUser' -Result 'Success'
    }
}

function Get-GsmLoginLockoutMinutes {
    <#
    .SYNOPSIS
        Pure rule: minutes a user name stays locked, given its failed login times (0 = not locked).
        Locked when MaxAttempts failures fall within the last LockoutMinutes; the lock ends
        LockoutMinutes after the most recent failure.
    #>
    param([datetime[]]$Failures = @(), [int]$MaxAttempts = 5, [int]$LockoutMinutes = 15, [datetime]$Now = (Get-Date))
    $recent = @($Failures | Where-Object { $_ -gt $Now.AddMinutes(-$LockoutMinutes) } | Sort-Object)
    if ($MaxAttempts -lt 1 -or $recent.Count -lt $MaxAttempts) { return 0 }
    [int][math]::Ceiling(($recent[-1].AddMinutes($LockoutMinutes) - $Now).TotalMinutes)
}

function Get-GsmLoginFailure {
    # Failed login times per lower-case user name, from login-attempts.json.
    $file = Get-GsmPath -Name LoginAttempts
    $map = @{}
    if (-not (Test-Path $file)) { return $map }
    try { $data = Get-Content -Path $file -Raw | ConvertFrom-Json -AsHashtable } catch { return $map }
    if ($data) { foreach ($k in $data.Keys) { $map[$k] = [datetime[]]@($data[$k] | ForEach-Object { [datetime]$_ }) } }
    $map
}

function Get-GsmWebLoginLockout {
    <#
    .SYNOPSIS
        Minutes until a user name may try to log in again (0 = not locked).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$UserName)
    $web = (Get-GsmSetting).Web
    $failures = (Get-GsmLoginFailure)[$UserName.ToLowerInvariant()]
    Get-GsmLoginLockoutMinutes -Failures $failures -MaxAttempts $web.LoginMaxAttempts -LockoutMinutes $web.LoginLockoutMinutes
}

function Register-GsmLoginResult {
    # Remembers a failed login (or forgets the failures after a good one), under a lock.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$UserName, [bool]$Success)
    $key = $UserName.ToLowerInvariant()
    $window = (Get-GsmSetting).Web.LoginLockoutMinutes
    Use-GsmLock -LockName 'login-attempts' -LockScript {
        $map = Get-GsmLoginFailure
        $now = Get-Date
        if ($Success) { $map.Remove($key) }
        else { $map[$key] = [datetime[]](@($map[$key] | Where-Object { $_ }) + $now) }
        # Keep only recent failures, so random user names do not pile up.
        $out = [ordered]@{}
        foreach ($k in $map.Keys) {
            $recent = @($map[$k] | Where-Object { $_ -and $_ -gt $now.AddMinutes(-$window) } | ForEach-Object { $_.ToString('o') })
            if ($recent) { $out[$k] = $recent }
        }
        $file = Get-GsmPath -Name LoginAttempts
        $out | ConvertTo-Json -Depth 3 | Set-Content -Path "$file.tmp" -Encoding utf8
        Protect-GsmFile -Path "$file.tmp"
        Move-Item -Path "$file.tmp" -Destination $file -Force
    }
}

function Test-GsmWebCredential {
    <#
    .SYNOPSIS
        True when user name and password match (constant-time comparison). Logs every login attempt.
    .DESCRIPTION
        After Web.LoginMaxAttempts failures a user name is locked for Web.LoginLockoutMinutes
        (settings.json): the password is then not even checked, which also keeps a script that
        guesses passwords from keeping the CPU busy with password hashing.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$UserName, [securestring]$Password)
    $UserName = "$UserName"
    $locked = Get-GsmWebLoginLockout -UserName $UserName
    $ok = $false
    if (-not $locked) {
        $user = Get-GsmWebUserStore | Where-Object UserName -eq $UserName | Select-Object -First 1
        if ($user -and $Password) {
            $hash = Get-GsmPasswordHash -Password $Password -Salt ([Convert]::FromBase64String($user.Salt)) -Iterations $user.Iterations
            $ok = Test-GsmBytesEqual -A $hash -B ([Convert]::FromBase64String($user.Hash))
        }
        Register-GsmLoginResult -UserName $UserName -Success $ok
    }
    # Record the person who tried to log in (not whoever used this runspace before).
    $previous = $script:GsmContext.AuditUser
    $script:GsmContext.AuditUser = $UserName
    try {
        if ($ok) {
            Write-GsmLog -Message "Aangemeld als '$UserName'" -Action 'Login' -Result 'Success'
        }
        elseif ($locked) {
            Write-GsmLog -Level WARNING -Message "Aanmelding voor '$UserName' geweigerd: geblokkeerd na te veel mislukte pogingen (nog $locked min)" -Action 'Login' -Result 'Locked' -WarningAction SilentlyContinue
        }
        else {
            Write-GsmLog -Level WARNING -Message "Mislukte aanmelding voor '$UserName'" -Action 'Login' -Result 'Failed' -WarningAction SilentlyContinue
        }
    }
    finally { $script:GsmContext.AuditUser = $previous }
    $ok
}

function Get-GsmWebSecret {
    <#
    .SYNOPSIS
        The web interface's session secret: made once (random, 256 bit) and kept in the config
        folder, readable by this user only. Whoever has it can forge a login cookie.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $file = Get-GsmPath -Name WebSecret
    if (-not (Test-Path $file)) {
        [Convert]::ToBase64String([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)) | Set-Content -Path $file
    }
    Protect-GsmFile -Path $file
    (Get-Content -Path $file -Raw).Trim()
}
