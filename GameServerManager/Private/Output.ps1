# Pure helpers for the live server output (no Docker calls).

function ConvertFrom-GsmOutputLine {
    <#
    .SYNOPSIS
        Turns "docker logs --timestamps" lines into objects (Time, Stamp, Text).
    .DESCRIPTION
        Terminal colour/control codes and carriage returns are removed (Unturned runs in a
        terminal). Lines that are empty afterwards, or match SkipPattern, are left out.
        With After (a Docker timestamp), only lines that are newer are returned, so a client
        that polls never gets the same line twice.
    #>
    param([string[]]$Lines = @(), [string]$After, [string]$SkipPattern)
    $esc = [char]27
    $afterTime = if ($After) { ConvertTo-GsmDockerTime $After } else { $null }
    foreach ($line in $Lines) {
        $stamp, $text = "$line" -split ' ', 2
        $time = ConvertTo-GsmDockerTime $stamp
        if ($null -eq $time) { continue }   # docker's own error lines have no timestamp
        if ($null -ne $afterTime -and $time -le $afterTime) { continue }
        $text = ("$text" -replace "$esc\[[0-9;?]*[A-Za-z]", '' -replace "$esc\][^\a]*\a", '' -replace "`r", '').TrimEnd()
        if (-not $text.Trim()) { continue }
        if ($SkipPattern -and $text -match $SkipPattern) { continue }
        [pscustomobject]@{ PSTypeName = 'Gsm.OutputLine'; Time = $time.LocalDateTime; Stamp = $stamp; Text = $text }
    }
}

function ConvertTo-GsmDockerTime {
    # Docker timestamps have up to 9 decimals; .NET reads at most 7. $null when not a timestamp.
    param([string]$Stamp)
    if ($Stamp -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$') { return $null }
    $parsed = [DateTimeOffset]::MinValue
    $ok = [DateTimeOffset]::TryParse(($Stamp -replace '(\.\d{7})\d+', '$1'), [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)
    if ($ok) { $parsed } else { $null }
}
