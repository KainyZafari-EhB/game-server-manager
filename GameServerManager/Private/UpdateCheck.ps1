# Is there a newer version? Image digests from Docker Hub, Steam builds from SteamCMD.

function Get-GsmRemoteImageDigest {
    <#
    .SYNOPSIS
        The digest Docker Hub has now for an image tag ("sha256:..."), without downloading it.
        $null for images from another registry (not checked).
    #>
    param([Parameter(Mandatory)][string]$Image, [int]$TimeoutSeconds = 10)
    if ($Image -match '@') { return $null }
    $ref = $Image
    $first = $ref.Split('/')[0]
    if ($ref.Contains('/') -and ($first -match '[.:]' -or $first -eq 'localhost')) {
        if ($first -notin 'docker.io', 'index.docker.io', 'registry-1.docker.io') { return $null }
        $ref = $ref.Substring($first.Length + 1)
    }
    $tag = 'latest'
    $i = $ref.LastIndexOf(':')
    if ($i -gt $ref.LastIndexOf('/')) { $tag = $ref.Substring($i + 1); $ref = $ref.Substring(0, $i) }
    if (-not $ref.Contains('/')) { $ref = "library/$ref" }
    $token = (Invoke-RestMethod -Uri "https://auth.docker.io/token?service=registry.docker.io&scope=repository:$($ref):pull" -TimeoutSec $TimeoutSeconds).token
    $accept = 'application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json'
    # HEAD requests do not count for Docker Hub's pull limit.
    $r = Invoke-WebRequest -Method Head -Uri "https://registry-1.docker.io/v2/$ref/manifests/$tag" -Headers @{ Authorization = "Bearer $token"; Accept = $accept } -TimeoutSec $TimeoutSeconds
    "$(@($r.Headers['Docker-Content-Digest'])[0])"
}

function Test-GsmImageCurrent {
    # True when one of the image's id/digests is the registry's digest now.
    param([string[]]$Digests = @(), [Parameter(Mandatory)][string]$Remote)
    [bool](@($Digests) | Where-Object { $_ -eq $Remote -or $_ -like "*@$Remote" })
}

function ConvertFrom-GsmSteamManifest {
    <#
    .SYNOPSIS
        Installed build, target build and state from the lines of an appmanifest_<id>.acf.
        StateFlags 4 = fully installed; anything else means the last update did not finish.
    #>
    param([string[]]$Lines = @())
    $v = @{}
    foreach ($l in $Lines) {
        if ($l -match '^\s*"(buildid|TargetBuildID|StateFlags)"\s+"(\d+)"' -and -not $v.ContainsKey($Matches[1])) { $v[$Matches[1]] = $Matches[2] }
    }
    if (-not $v.Count) { return $null }
    [pscustomobject]@{
        BuildId       = $v['buildid']
        TargetBuildId = $v['TargetBuildID']
        StateFlags    = [int]"0$($v['StateFlags'])"
        Complete      = ($v['StateFlags'] -eq '4')
    }
}

function Get-GsmSteamBuild {
    # The Steam manifest of a server's game (from its volume), or $null when the game has no Steam key.
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$GameProfile)
    $steam = Get-GsmOptional $GameProfile 'Steam'
    if (-not $steam) { return $null }
    $lines = Invoke-GsmOnSingleHost -GsmHost (Get-GsmHost -Name $Record.Host) -ScriptBlock $script:HostScript.SteamManifest `
        -ArgumentList $Record.Volume, ([string]$steam.AppId), (Get-GsmSetting).Backup.HelperImage
    ConvertFrom-GsmSteamManifest -Lines @($lines)
}

function Get-GsmUpdateMessage {
    # One Dutch sentence about what is new, from a Test-GameServerUpdate check.
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Check, [string]$Image)
    $parts = @()
    if ($Check.Game -and $Check.Game.Available) {
        $parts += "nieuwe spelversie (Steam build $($Check.Game.Latest), nu $($Check.Game.Installed))"
    }
    elseif ($Check.Game -and $Check.Game.Failed) {
        $parts += "de spelupdate bij het starten is mislukt (build $($Check.Game.Installed), nieuwste $($Check.Game.Latest))"
    }
    if ($Check.Image -and $Check.Image.Available) { $parts += "nieuwe Docker-image ($Image)" }
    if (-not $parts) { return "Server '$Name' heeft de nieuwste versie." }
    "Nieuwe versie voor '$Name': $($parts -join ' en '). Klik op Bijwerken (of Update-GameServer $Name) om hem te installeren."
}
