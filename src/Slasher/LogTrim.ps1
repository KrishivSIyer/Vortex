#Requires -Version 5.1
<#
.SYNOPSIS
    ANSI-stripping, deduplicating, assertion-preserving test/build log trimmer.
#>

$script:AnsiRegex = [regex]'\x1B\[[0-9;]*[A-Za-z]'

function Invoke-OrchLogTrim {
    <#
    .SYNOPSIS
        Compresses verbose test/build logs by stripping ANSI codes, dropping passing noise,
        deduplicating repeated lines/frames, and capping total lines to MaxLogLines.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$LogText,

        [Parameter()]
        [ValidateRange(1, 5000)]
        [int]$MaxLogLines = 40
    )

    if ([string]::IsNullOrWhiteSpace($LogText)) {
        return ''
    }

    # 1. Strip ANSI escape sequences
    $clean = $script:AnsiRegex.Replace($LogText, '')
    $rawLines = $clean -split '\r?\n'

    # 2. Drop blank lines and passing test noise
    $filtered = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $rawLines) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrEmpty($trimmed)) {
            continue
        }
        # Drop Pester passing lines ([+]), pytest PASSED lines, and checkmark pass lines
        if ($trimmed -match '^\[\+\]\s+' -or $trimmed -match '\bPASSED\b' -or $trimmed -match '^\u2713\s+') {
            continue
        }
        $filtered.Add($line.TrimEnd())
    }

    if ($filtered.Count -eq 0) {
        return ''
    }

    # 3. Deduplicate repeated lines (preserve first occurrence order, collapse duplicates)
    $seenCounts = @{}
    $orderedKeys = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $filtered) {
        $key = $line.Trim()
        if ($seenCounts.ContainsKey($key)) {
            $seenCounts[$key] += 1
        }
        else {
            $seenCounts[$key] = 1
            $orderedKeys.Add($line)
        }
    }

    $deduped = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $orderedKeys) {
        $count = $seenCounts[$line.Trim()]
        if ($count -gt 1) {
            $deduped.Add("$line [x$count]")
        }
        else {
            $deduped.Add($line)
        }
    }

    # 4. Cap output to MaxLogLines (preserve head error context and tail failing assertion)
    if ($deduped.Count -le $MaxLogLines) {
        return ($deduped -join "`n")
    }

    if ($MaxLogLines -le 2) {
        return (($deduped[0..($MaxLogLines - 1)]) -join "`n")
    }

    $available = $MaxLogLines - 1
    $headCount = [int][math]::Floor($available / 2)
    $tailCount = $available - $headCount
    $omitted = $deduped.Count - $available

    $result = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $headCount; $i++) {
        $result.Add($deduped[$i])
    }
    $result.Add("... [truncated $omitted lines] ...")
    for ($j = $deduped.Count - $tailCount; $j -lt $deduped.Count; $j++) {
        $result.Add($deduped[$j])
    }

    return ($result -join "`n")
}
