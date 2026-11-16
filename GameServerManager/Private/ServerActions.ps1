function Invoke-GsmServerAction {
    <#
    .SYNOPSIS
        Shared implementation of Start/Stop: groups servers per host and runs all hosts in parallel.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Name,
        [Parameter(Mandatory)][ValidateSet('Start', 'Stop')][string]$Action,
        [string]$StartedBy = 'user'
    )
    $settings = Get-GsmSetting
    $records = foreach ($n in $Name) {
        $rec = Get-GsmServerRecord -Name $n
        if (-not $rec) { throw "Onbekende server '$n'." }
        $rec
    }

    $byHost = $records | Group-Object Host
    $hosts = @(Get-GsmHost -Name @($byHost.Name))
    $argumentMap = @{}
    foreach ($g in $byHost) {
        $containers = [string[]]@($g.Group.Container)
        $argumentMap[$g.Name] = if ($Action -eq 'Start') { @(, $containers) } else { @($containers, $settings.StopTimeoutSeconds) }
    }
    $sb = if ($Action -eq 'Start') { $script:HostScript.StartContainer } else { $script:HostScript.StopContainer }

    $failures = [System.Collections.Generic.List[string]]::new()
    foreach ($r in Invoke-GsmOnHost -GsmHost $hosts -ScriptBlock $sb -ArgumentMap $argumentMap) {
        $group = $byHost | Where-Object Name -eq $r.Host
        foreach ($rec in $group.Group) {
            if ($r.Success) {
                $rec.DesiredState = if ($Action -eq 'Start') { 'Running' } else { 'Stopped' }
                if ($Action -eq 'Start') { $rec.LastStartedBy = $StartedBy }
                if ($Action -eq 'Start' -and $StartedBy -eq 'user') {
                    # A manual start clears the crash history.
                    $rec.RestartAttempts = @(); $rec.LastRecoveredAt = $null; $rec.RecoveryFailed = $false
                }
                Save-GsmServerRecord -Record $rec
                Write-GsmLog -Message "Server '$($rec.Name)': $Action gelukt" -HostName $r.Host -Server $rec.Name -Action "${Action}Server" -Result 'Success'
            }
            else {
                $failures.Add("$($rec.Name) ($($r.Host)): $($r.Error)")
                Write-GsmLog -Level ERROR -Message "Server '$($rec.Name)': $Action mislukt: $($r.Error)" -HostName $r.Host -Server $rec.Name -Action "${Action}Server" -Result 'Failed'
            }
        }
    }
    if ($failures.Count) {
        Write-Error -Message ("$Action mislukt voor: " + ($failures -join '; '))
    }
}
