function Get-GsmHost {
    <#
    .SYNOPSIS
        Lists the hosts from hosts.csv (columns: Name, Address, Transport, User, Port, KeyFile;
        Port and KeyFile are optional and only used for SSH).
    .PARAMETER Name
        Host name(s). Throws when a requested host does not exist.
    #>
    [CmdletBinding()]
    param([Parameter(ValueFromPipelineByPropertyName)][string[]]$Name)

    process {
        $all = @(Import-Csv -Path (Get-GsmPath -Name Hosts) | ForEach-Object { ConvertTo-GsmHost $_ })
        if (-not $Name) { return $all }
        foreach ($n in $Name) {
            $match = $all | Where-Object Name -eq $n
            if (-not $match) { throw "Host '$n' bestaat niet. Bekende hosts: $(@($all | ForEach-Object Name) -join ', ')" }
            $match
        }
    }
}

function Add-GsmHost {
    <#
    .SYNOPSIS
        Adds a host to hosts.csv.
    .EXAMPLE
        Add-GsmHost -Name pc-jan -Address 192.168.1.20 -Transport SSH -User jan
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$')][string]$Name,
        [Parameter(Mandatory)][string]$Address,
        [ValidateSet('Local', 'WinRM', 'SSH')][string]$Transport,
        [string]$User = '',
        [ValidateRange(1, 65535)][int]$Port,
        [string]$KeyFile = ''
    )

    $existing = @(Get-GsmHost)
    if (@($existing | ForEach-Object Name) -contains $Name) { throw "Host '$Name' bestaat al." }
    if (-not $Transport) { $Transport = if (Test-GsmLocalAddress $Address) { 'Local' } else { 'WinRM' } }

    $portText = if ($Port) { "$Port" } else { '' }
    $row = [pscustomobject]@{ Name = $Name; Address = $Address; Transport = $Transport; User = $User; Port = $portText; KeyFile = $KeyFile }
    if ($PSCmdlet.ShouldProcess($Name, 'Add host')) {
        # Rewrite the whole file so older CSVs without the Port/KeyFile columns get them.
        $rows = @(Import-Csv -Path (Get-GsmPath -Name Hosts) | ForEach-Object { ConvertTo-GsmHost $_ } |
            Select-Object Name, Address, Transport, User, Port, KeyFile) + $row
        $rows | Export-Csv -Path (Get-GsmPath -Name Hosts) -Encoding utf8
        Write-GsmLog -Message "Host '$Name' ($Address, $Transport) toegevoegd" -HostName $Name -Action 'AddHost' -Result 'Success'
        ConvertTo-GsmHost $row
    }
}

function Remove-GsmHost {
    <#
    .SYNOPSIS
        Removes a host from hosts.csv. Refuses while game servers are registered on it.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory, ValueFromPipelineByPropertyName)][string]$Name)

    process {
        $null = Get-GsmHost -Name $Name   # throws when unknown
        $servers = @(Get-GsmServerRecord | Where-Object Host -eq $Name)
        if ($servers) {
            throw "Host '$Name' heeft nog servers: $($servers.Name -join ', '). Verwijder of verplaats die eerst."
        }
        if ($PSCmdlet.ShouldProcess($Name, 'Remove host')) {
            $file = Get-GsmPath -Name Hosts
            $rows = @(Import-Csv -Path $file | Where-Object Name -ne $Name)
            if ($rows) {
                $rows | Export-Csv -Path $file -Encoding utf8
            }
            else {
                Set-Content -Path $file -Value '"Name","Address","Transport","User","Port","KeyFile"' -Encoding utf8
            }
            Write-GsmLog -Message "Host '$Name' verwijderd" -HostName $Name -Action 'RemoveHost' -Result 'Success'
        }
    }
}

function Test-GsmHost {
    <#
    .SYNOPSIS
        Checks in parallel whether each host is reachable and runs Docker.
    #>
    [CmdletBinding()]
    param([string[]]$Name)

    $hosts = @(Get-GsmHost -Name $Name)
    foreach ($r in Invoke-GsmOnHost -GsmHost $hosts -ScriptBlock $script:HostScript.DockerVersion) {
        [pscustomobject]@{
            PSTypeName    = 'Gsm.HostStatus'
            Host          = $r.Host
            Online        = $r.Success
            DockerVersion = if ($r.Success) { $r.Output } else { $null }
            Error         = $r.Error
        }
    }
}

function Get-GsmHostResource {
    <#
    .SYNOPSIS
        Gets free RAM, CPU cores and free disk space of each host, in parallel.
    #>
    [CmdletBinding()]
    param([string[]]$Name)

    $hosts = @(Get-GsmHost -Name $Name)
    foreach ($r in Invoke-GsmOnHost -GsmHost $hosts -ScriptBlock $script:HostScript.Resources) {
        if (-not $r.Success) {
            Write-GsmLog -Level WARNING -Message "Resources van host '$($r.Host)' niet opvraagbaar: $($r.Error)" -HostName $r.Host -Action 'GetResources' -Result 'Failed'
            continue
        }
        [pscustomobject]@{
            PSTypeName   = 'Gsm.HostResource'
            Host         = $r.Host
            FreeMemoryGB = $r.Output.FreeMemoryGB
            CpuCores     = $r.Output.CpuCores
            FreeDiskGB   = $r.Output.FreeDiskGB
        }
    }
}
