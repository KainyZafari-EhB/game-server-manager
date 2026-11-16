function Get-GameProfile {
    <#
    .SYNOPSIS
        Lists the available game profiles.
    .DESCRIPTION
        Profiles ship in the module's Profiles folder. Extra profiles can be dropped into the
        'profiles' folder of the configuration directory; a profile there with the same Id
        overrides the built-in one. No code changes needed to add a game.
    #>
    [CmdletBinding()]
    param([string]$Id)

    $folders = @((Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Profiles'), (Get-GsmPath -Name Profiles))
    $profiles = [ordered]@{}
    foreach ($folder in $folders) {
        if (-not (Test-Path $folder)) { continue }
        foreach ($file in Get-ChildItem -Path $folder -Filter '*.psd1' -File) {
            try {
                $data = Import-PowerShellDataFile -Path $file.FullName
            }
            catch {
                Write-GsmLog -Level WARNING -Message "Profiel '$($file.Name)' kon niet geladen worden: $($_.Exception.Message)" -Action 'LoadProfile' -Result 'Failed'
                continue
            }
            $problems = Test-GsmGameProfile -GameProfile $data
            if ($problems.Count) {
                Write-GsmLog -Level WARNING -Message "Profiel '$($file.Name)' overgeslagen: $($problems -join '; ')" -Action 'LoadProfile' -Result 'Invalid'
                continue
            }
            $data.Source = $file.FullName
            $profiles[$data.Id] = [pscustomobject]$data
        }
    }

    if ($Id) {
        if (-not $profiles.Contains($Id)) {
            throw "Onbekende game '$Id'. Beschikbaar: $($profiles.Keys -join ', ')"
        }
        return $profiles[$Id]
    }
    $profiles.Values
}
