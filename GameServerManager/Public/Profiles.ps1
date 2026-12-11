$script:ProfileCache = $null

function Get-GsmBuiltInProfileFolder {
    (Get-Item -LiteralPath (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Profiles')).FullName
}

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

    $builtInFolder = Get-GsmBuiltInProfileFolder
    $folders = @($builtInFolder, (Get-GsmPath -Name Profiles))
    $files = @(foreach ($folder in $folders) {
            if (Test-Path $folder) { Get-ChildItem -Path $folder -Filter '*.psd1' -File }
        })
    # Parsed once and kept until a profile file is added, removed or changed.
    $key = ($files | ForEach-Object { '{0}|{1}|{2}' -f $_.FullName, $_.LastWriteTimeUtc.Ticks, $_.Length }) -join ';'
    if (-not $script:ProfileCache -or $script:ProfileCache.Key -ne $key) {
        $loaded = [ordered]@{}
        foreach ($file in $files) {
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
            # BuiltIn: ships with the module. Own profiles (also ones that override a built-in Id) can be removed.
            $data.BuiltIn = ($file.DirectoryName -eq $builtInFolder)
            $loaded[$data.Id] = [pscustomobject]$data
        }
        $script:ProfileCache = @{ Key = $key; Profiles = $loaded }
    }
    $profiles = $script:ProfileCache.Profiles

    if ($Id) {
        if (-not $profiles.Contains($Id)) {
            throw "Onbekende game '$Id'. Beschikbaar: $($profiles.Keys -join ', ')"
        }
        return $profiles[$Id]
    }
    $profiles.Values
}
