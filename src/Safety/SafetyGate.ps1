#Requires -Version 5.1
<#
.SYNOPSIS
    Fail-closed safety classifier and per-agent trust policy gate.
.DESCRIPTION
    Evaluates issue text, changed file paths, and agent sandbox capability
    against the 5 sensitive categories defined in the JARVIS-Ops V2 blueprint:
    Auth/Crypto, Secrets/Env, Data/Migrations, Dependencies, and CI/CD & Orchestrator Config.
#>

$script:SafetyKeywordPatterns = [ordered]@{
    'Auth/Crypto'     = '(?i)\b(auth|authentication|authorization|oauth|jwt|session|crypto|cryptography|keys)\b'
    'Secrets/Env'     = '(?i)(^|[\s/\\`"''`])\.env\b|\b(secret|secrets|credential|credentials|vault)\b'
    'Data/Migrations' = '(?i)\b(migration|migrations|schema|drop|delete|alembic|prisma)\b'
    'Dependencies'    = '(?i)(\.psd1\b|\bpackage\.json\b|\bpyproject\.toml\b|\.lock\b|\brequirements[^\s/\\]*\.txt\b)'
    'CI/CD & Config'  = '(?i)(\.github/|\bdockerfile\b|\borchestrator\.json\b|\bsafetygate\.ps1\b)'
}

$script:SafetyPathPatterns = [ordered]@{
    'Auth/Crypto'     = '(?i)(^|/)(auth|oauth|jwt|session|crypto|keys)(/|\.|_|-|$)'
    'Secrets/Env'     = '(?i)(^|/)(\.env(\.|$)|.*secret.*|.*credential.*|vault(/|\.|$))'
    'Data/Migrations' = '(?i)(^|/)(migration|migrations|schema|alembic|prisma)(/|\.|_|-|$)'
    'Dependencies'    = '(?i)(\.psd1$|\.lock$|(^|/)package\.json$|(^|/)pyproject\.toml$|(^|/)requirements[^/]*\.txt$)'
    'CI/CD & Config'  = '(?i)(^\.github/|/\.github/|(^|/)Dockerfile(\.|$)|(^|/)orchestrator\.json$|(^|/)SafetyGate\.ps1$)'
}

function Find-SafetyMatch {
    <#
    .SYNOPSIS
        Scans issue text and changed file paths for sensitive category matches.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$IssueText,

        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$ChangedFiles
    )

    $matchesFound = [System.Collections.Generic.List[string]]::new()

    if (-not [string]::IsNullOrWhiteSpace($IssueText)) {
        foreach ($category in $script:SafetyKeywordPatterns.Keys) {
            $pattern = $script:SafetyKeywordPatterns[$category]
            $regexMatch = [regex]::Match($IssueText, $pattern)
            if ($regexMatch.Success) {
                $matchesFound.Add("$category (issue): $($regexMatch.Value.Trim())")
            }
        }
    }

    if ($null -ne $ChangedFiles) {
        foreach ($rawPath in $ChangedFiles) {
            if ([string]::IsNullOrWhiteSpace($rawPath)) {
                continue
            }
            $normalized = $rawPath.Replace('\', '/').Trim()
            if ($normalized.StartsWith('./')) {
                $normalized = $normalized.Substring(2)
            }
            foreach ($category in $script:SafetyPathPatterns.Keys) {
                $pattern = $script:SafetyPathPatterns[$category]
                if ($normalized -match $pattern) {
                    $matchesFound.Add("$category (path): $normalized")
                }
            }
        }
    }

    return $matchesFound.ToArray()
}

function Test-OrchSafety {
    <#
    .SYNOPSIS
        Evaluates autonomy mode safety using sensitive scope detection and agent trust policy.
    .DESCRIPTION
        Enforces fail-closed behavior: if RequestedMode is invalid, IssueText is empty/null,
        AgentProfile is missing/malformed, or any exception occurs during evaluation,
        auto mode is downgraded to gated.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$RequestedMode,

        [Parameter()]
        [AllowNull()]
        [object]$AgentProfile,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$IssueText,

        [Parameter()]
        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$ChangedFiles = @()
    )

    $reasons = [System.Collections.Generic.List[string]]::new()
    $sensitiveMatches = [System.Collections.Generic.List[string]]::new()
    $failClosed = $false
    $sandboxCapable = $null
    $allowedModes = @('guided', 'gated', 'auto')
    $normalizedRequested = if ($null -eq $RequestedMode) { '' } else { $RequestedMode.Trim().ToLowerInvariant() }
    $effectiveMode = 'gated'

    try {
        if ($allowedModes -notcontains $normalizedRequested) {
            $failClosed = $true
            $reasons.Add("Invalid or missing requested mode '$RequestedMode'; failing closed to 'gated'.")
            $normalizedRequested = if ([string]::IsNullOrWhiteSpace($normalizedRequested)) { 'unknown' } else { $normalizedRequested }
        }
        else {
            $effectiveMode = $normalizedRequested
        }

        if ([string]::IsNullOrWhiteSpace($IssueText)) {
            $failClosed = $true
            $reasons.Add('Issue text is empty or missing; failing closed for safety classification.')
        }

        $detected = @(Find-SafetyMatch -IssueText $IssueText -ChangedFiles $ChangedFiles)
        foreach ($entry in $detected) {
            $sensitiveMatches.Add($entry)
        }
        if ($sensitiveMatches.Count -gt 0) {
            $reasons.Add("Sensitive scope detected: $($sensitiveMatches -join '; ').")
        }

        if ($null -eq $AgentProfile) {
            $failClosed = $true
            $reasons.Add('Agent profile is null or missing; sandbox capability cannot be verified.')
        }
        else {
            $hasSandboxProp = $false
            $rawSandbox = $null
            if ($AgentProfile -is [hashtable]) {
                if ($AgentProfile.ContainsKey('sandbox_capable')) {
                    $hasSandboxProp = $true
                    $rawSandbox = $AgentProfile['sandbox_capable']
                }
            }
            elseif ($AgentProfile.PSObject.Properties.Name -contains 'sandbox_capable') {
                $hasSandboxProp = $true
                $rawSandbox = $AgentProfile.sandbox_capable
            }

            if (-not $hasSandboxProp -or ($rawSandbox -isnot [bool])) {
                $failClosed = $true
                $reasons.Add('Agent profile is malformed (missing boolean sandbox_capable property).')
            }
            else {
                $sandboxCapable = [bool]$rawSandbox
                if (-not $sandboxCapable -and $normalizedRequested -eq 'auto') {
                    $reasons.Add('Selected agent CLI is not sandbox_capable; blocked from auto mode.')
                }
            }
        }

        if ($normalizedRequested -eq 'auto') {
            if ($failClosed -or $sensitiveMatches.Count -gt 0 -or $sandboxCapable -ne $true) {
                $effectiveMode = 'gated'
            }
            else {
                $effectiveMode = 'auto'
            }
        }
    }
    catch {
        $failClosed = $true
        $effectiveMode = 'gated'
        $reasons.Add("Safety classifier exception (failing closed to 'gated'): $($_.Exception.Message)")
    }

    $downgraded = ($normalizedRequested -ne $effectiveMode)

    return [PSCustomObject]@{
        RequestedMode       = $normalizedRequested
        EffectiveMode       = $effectiveMode
        Downgraded          = $downgraded
        FailClosed          = $failClosed
        AgentSandboxCapable = $sandboxCapable
        SensitiveMatches    = $sensitiveMatches.ToArray()
        Reasons             = $reasons.ToArray()
    }
}
