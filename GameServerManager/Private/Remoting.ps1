function Test-GsmLocalAddress {
    param([string]$Address)
    $Address -in @('localhost', '127.0.0.1', '::1', '.', [Environment]::MachineName)
}

function ConvertTo-GsmHost {
    param([Parameter(Mandatory)]$Row)
    $transport = if ($Row.PSObject.Properties['Transport'] -and $Row.Transport) { $Row.Transport }
                 elseif (Test-GsmLocalAddress $Row.Address) { 'Local' }
                 else { 'WinRM' }
    $optional = @{}
    foreach ($col in 'User', 'Port', 'KeyFile') {
        $optional[$col] = if ($Row.PSObject.Properties[$col]) { $Row.$col } else { '' }
    }
    [pscustomobject]@{
        PSTypeName = 'Gsm.Host'
        Name       = $Row.Name
        Address    = $Row.Address
        Transport  = $transport
        User       = $optional.User
        Port       = $optional.Port
        KeyFile    = $optional.KeyFile
    }
}

function Get-GsmRemotingParameter {
    <#
    .SYNOPSIS
        Builds the Invoke-Command parameters for a host (WinRM or SSH transport).
    #>
    param([Parameter(Mandatory)]$GsmHost)
    switch ($GsmHost.Transport) {
        'Local' { $null }
        'SSH' {
            $p = @{ HostName = $GsmHost.Address }
            if ($GsmHost.PSObject.Properties['User'] -and $GsmHost.User) { $p.UserName = $GsmHost.User }
            if ($GsmHost.PSObject.Properties['Port'] -and $GsmHost.Port) { $p.Port = [int]$GsmHost.Port }
            if ($GsmHost.PSObject.Properties['KeyFile'] -and $GsmHost.KeyFile) { $p.KeyFilePath = $GsmHost.KeyFile }
            # Extra ssh options from settings.json, e.g. { "StrictHostKeyChecking": "accept-new" }
            $options = (Get-GsmSetting).Ssh.Options
            if ($options -and $options.Count) { $p.Options = $options }
            $p
        }
        default { @{ ComputerName = $GsmHost.Address } }   # WinRM
    }
}

function Invoke-GsmOnHost {
    <#
    .SYNOPSIS
        Runs a script block on one or more hosts in parallel.
    .DESCRIPTION
        Local hosts run the script block in-process; remote hosts use PowerShell Remoting.
        The script block runs on the target, so it must be self-contained (no module functions)
        and compatible with Windows PowerShell 5.1.
        Returns one result object per host: Host, Success, Output, Error. Never throws for a
        single host failure, so one broken host does not stop the others.
    .PARAMETER ArgumentMap
        Optional per-host arguments: @{ '<host name>' = @(arg1, arg2) }. Overrides ArgumentList.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$GsmHost,
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [object[]]$ArgumentList = @(),
        [hashtable]$ArgumentMap,
        [int]$ThrottleLimit = 8
    )

    $code = $ScriptBlock.ToString()
    $jobs = foreach ($h in $GsmHost) {
        # Plain assignment (not `$x = if ...`): an if-expression would unroll nested arrays.
        $hostArgs = $ArgumentList
        if ($ArgumentMap -and $ArgumentMap.ContainsKey($h.Name)) { $hostArgs = $ArgumentMap[$h.Name] }
        [pscustomobject]@{
            Name     = $h.Name
            Remoting = Get-GsmRemotingParameter -GsmHost $h
            Args     = [object[]]$hostArgs
        }
    }

    # Script blocks are bound to the runspace that created them, so each parallel
    # runspace rebuilds it from text.
    $jobs | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
        $job = $_
        $sb = [scriptblock]::Create($using:code)
        try {
            if ($null -eq $job.Remoting) {
                $hostArgs = $job.Args
                $out = & $sb @hostArgs
            }
            else {
                $remoting = $job.Remoting
                $out = Invoke-Command @remoting -ScriptBlock $sb -ArgumentList $job.Args -ErrorAction Stop
            }
            [pscustomobject]@{ Host = $job.Name; Success = $true; Output = $out; Error = $null }
        }
        catch {
            [pscustomobject]@{ Host = $job.Name; Success = $false; Output = $null; Error = $_.Exception.Message }
        }
    }
}

function Invoke-GsmOnSingleHost {
    <#
    .SYNOPSIS
        Runs a script block on exactly one host and returns its output, or throws on failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$GsmHost,
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [object[]]$ArgumentList = @()
    )
    $result = Invoke-GsmOnHost -GsmHost $GsmHost -ScriptBlock $ScriptBlock -ArgumentList $ArgumentList
    if (-not $result.Success) {
        throw "Host '$($GsmHost.Name)': $($result.Error)"
    }
    $result.Output
}
