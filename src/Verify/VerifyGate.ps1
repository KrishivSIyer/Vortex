#Requires -Version 5.1
<#
.SYNOPSIS
    Change-aware deterministic verification gate, post-build safety audit,
    regression auto-rollback, and adversarial diff-only critic review.
#>

function Invoke-OrchVerifyGate {
    <#
    .SYNOPSIS
        Inspects changed files, runs relevant static analysis / tests, audits diff safety,
        trims failure logs, and auto-rolls back if a retry regresses.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [string]$WorktreePath = (Get-Location).Path,

        [Parameter()]
        [PSCustomObject]$Config,

        [Parameter()]
        [string]$RequestedMode = 'gated',

        [Parameter()]
        [AllowNull()]
        [object]$AgentProfile,

        [Parameter()]
        [string]$IssueText = 'Post-build diff verification audit.',

        [Parameter()]
        [AllowNull()]
        [string[]]$ChangedFiles,

        [Parameter()]
        [string]$BaseRef,

        [Parameter()]
        [int]$PreviousFailureCount = -1,

        [Parameter()]
        [scriptblock]$CheckRunner
    )

    if ($null -eq $Config) {
        $Config = Get-OrchConfig
    }
    if ($null -eq $AgentProfile) {
        $defaultProfileName = @($Config.agents.roles.builder)[0]
        $AgentProfile = $Config.agents.profiles.$defaultProfileName
    }

    $files = if ($PSBoundParameters.ContainsKey('ChangedFiles') -and $null -ne $ChangedFiles) {
        @($ChangedFiles)
    }
    else {
        @(Get-OrchChangedFiles -WorktreePath $WorktreePath -BaseRef $BaseRef)
    }

    $safetyDecision = Test-OrchSafety `
        -RequestedMode $RequestedMode `
        -AgentProfile $AgentProfile `
        -IssueText $IssueText `
        -ChangedFiles $files

    $psFiles = @($files | Where-Object { $_ -match '\.(ps1|psm1|psd1)$' })
    $repoPsFiles = @(Get-ChildItem -Path $WorktreePath -Recurse -File -Include '*.ps1', '*.psm1', '*.psd1' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '[\\/](\.git|\.runs|node_modules)[\\/]' })
    $runAnalyzer = ($psFiles.Count -gt 0 -and $repoPsFiles.Count -gt 0)
    $runPester = ($psFiles.Count -gt 0 -and $repoPsFiles.Count -gt 0)

    $checksRun = [System.Collections.Generic.List[string]]::new()
    $checksSkipped = [System.Collections.Generic.List[string]]::new()
    $rawErrorLines = [System.Collections.Generic.List[string]]::new()
    $failureCount = 0

    if ($null -ne $CheckRunner) {
        if ($psFiles.Count -gt 0) {
            $checksRun.Add('CustomCheckRunner')
            $runnerRes = & $CheckRunner $WorktreePath $files
            if (-not $runnerRes.Passed) {
                $failureCount = if ($runnerRes.PSObject.Properties.Name -contains 'FailureCount') {
                    [int]$runnerRes.FailureCount
                }
                else {
                    1
                }
                if ($runnerRes.PSObject.Properties.Name -contains 'RawErrors' -and -not [string]::IsNullOrWhiteSpace([string]$runnerRes.RawErrors)) {
                    $rawErrorLines.Add([string]$runnerRes.RawErrors)
                }
            }
        }
        else {
            $checksSkipped.Add('PSScriptAnalyzer (docs/non-code changes only)')
            $checksSkipped.Add('Pester (docs/non-code changes only)')
        }
    }
    else {
        if ($runAnalyzer) {
            $checksRun.Add('PSScriptAnalyzer')
            $srcPath = Join-Path -Path $WorktreePath -ChildPath 'src'
            $orchPath = Join-Path -Path $WorktreePath -ChildPath 'orch.ps1'
            $findings = @()
            if (Test-Path -Path $srcPath -PathType Container) {
                $findings += Invoke-ScriptAnalyzer -Path $srcPath -Recurse -Severity Error
            }
            if (Test-Path -Path $orchPath -PathType Leaf) {
                $findings += Invoke-ScriptAnalyzer -Path $orchPath -Severity Error
            }
            if ($findings.Count -gt 0) {
                $failureCount += $findings.Count
                foreach ($f in $findings) {
                    $rawErrorLines.Add("[PSScriptAnalyzer] $($f.RuleName) in $($f.ScriptName):$($f.Line) - $($f.Message)")
                }
            }
        }
        else {
            $checksSkipped.Add('PSScriptAnalyzer (no PowerShell files in target repo)')
        }

        $testsPath = Join-Path -Path $WorktreePath -ChildPath 'tests'
        $hasPesterTests = (Test-Path -Path $testsPath -PathType Container) -and (@(Get-ChildItem -Path $testsPath -Filter '*.Tests.ps1' -File -ErrorAction SilentlyContinue).Count -gt 0)
        if ($runPester -and $hasPesterTests) {
            $checksRun.Add('Pester')
            $pesterCfg = New-PesterConfiguration
            $pesterCfg.Run.Path = $testsPath
            $pesterCfg.Output.Verbosity = 'None'
            $pesterCfg.TestRegistry.Enabled = $false
            $pesterCfg.Run.PassThru = $true
            $pesterRes = Invoke-Pester -Configuration $pesterCfg
            if ($pesterRes.FailedCount -gt 0) {
                $failureCount += $pesterRes.FailedCount
                foreach ($failedTest in @($pesterRes.Failed)) {
                    $msg = if ($failedTest.ErrorRecord) { $failedTest.ErrorRecord.Exception.Message } else { 'Assertion failed' }
                    $rawErrorLines.Add("[Pester] $($failedTest.ExpandedName): $msg")
                }
            }
        }
        else {
            $checksSkipped.Add('Pester (no tests/*.Tests.ps1 found)')
            $packageJsonPath = Join-Path -Path $WorktreePath -ChildPath 'package.json'
            $hasNpmTest = $false
            if (Test-Path -Path $packageJsonPath -PathType Leaf) {
                try {
                    $pkg = Get-Content -Path $packageJsonPath -Raw | ConvertFrom-Json
                    if ($pkg.PSObject.Properties.Name -contains 'scripts' -and $null -ne $pkg.scripts -and $pkg.scripts.PSObject.Properties.Name -contains 'test') {
                        $testScript = [string]$pkg.scripts.test
                        if (-not [string]::IsNullOrWhiteSpace($testScript) -and $testScript -notmatch 'no test specified') {
                            $hasNpmTest = $true
                        }
                    }
                }
                catch {
                    $hasNpmTest = $false
                }
            }

            $hasPytestMarkers = (Test-Path -Path (Join-Path -Path $WorktreePath -ChildPath 'pytest.ini') -PathType Leaf) -or
                (Test-Path -Path (Join-Path -Path $WorktreePath -ChildPath 'pyproject.toml') -PathType Leaf) -or
                (@(Get-ChildItem -Path $WorktreePath -Recurse -Filter 'test_*.py' -File -ErrorAction SilentlyContinue).Count -gt 0)

            if ($hasNpmTest -and $null -ne (Get-Command -Name 'npm' -ErrorAction SilentlyContinue)) {
                $checksRun.Add('npm test')
                Push-Location -Path $WorktreePath
                try {
                    $npmOut = & npm test 2>&1
                    if ($LASTEXITCODE -ne 0) {
                        $failureCount += 1
                        $rawErrorLines.Add("[npm test] $(($npmOut | ForEach-Object { $_.ToString() }) -join "`n")")
                    }
                }
                finally {
                    Pop-Location
                }
            }
            elseif ($hasPytestMarkers -and $null -ne (Get-Command -Name 'pytest' -ErrorAction SilentlyContinue)) {
                $checksRun.Add('pytest')
                Push-Location -Path $WorktreePath
                try {
                    $pyOut = & pytest 2>&1
                    if ($LASTEXITCODE -ne 0) {
                        $failureCount += 1
                        $rawErrorLines.Add("[pytest] $(($pyOut | ForEach-Object { $_.ToString() }) -join "`n")")
                    }
                }
                finally {
                    Pop-Location
                }
            }
            else {
                $checksSkipped.Add('Project tests (no supported test runner detected)')
            }
        }
    }

    $passed = ($failureCount -eq 0)
    $slashedErrors = ''
    if (-not $passed) {
        $maxLines = [int]$Config.token_slasher.max_log_lines
        $slashedErrors = Invoke-OrchLogTrim -LogText ($rawErrorLines -join "`n") -MaxLogLines $maxLines
    }

    $rolledBack = $false
    $rollbackCommit = ''
    if ($PreviousFailureCount -ge 0 -and $failureCount -gt $PreviousFailureCount) {
        $rollback = Invoke-OrchRollback -WorktreePath $WorktreePath
        $rolledBack = $rollback.RolledBack
        $rollbackCommit = $rollback.Commit
    }

    return [PSCustomObject]@{
        Passed         = $passed
        ChecksRun      = $checksRun.ToArray()
        ChecksSkipped  = $checksSkipped.ToArray()
        FailureCount   = $failureCount
        SlashedErrors  = $slashedErrors
        SafetyDecision = $safetyDecision
        RolledBack     = $rolledBack
        RollbackCommit = $rollbackCommit
        ChangedFiles   = $files
    }
}

function Invoke-CriticReview {
    <#
    .SYNOPSIS
        Runs an adversarial diff-only review using SPEC.md + git diff -U3 and parses
        VERDICT: APPROVE vs VERDICT: REQUEST_CHANGES.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config,

        [Parameter(Mandatory)]
        [string]$SpecText,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$CompactDiff,

        [Parameter()]
        [string]$Mode = 'gated',

        [Parameter()]
        [string]$WorkingDirectory = (Get-Location).Path,

        [Parameter()]
        [switch]$Mock,

        [Parameter()]
        [scriptblock]$CliRunner
    )

    $template = Get-AgentPromptTemplate -Role 'critic'
    $rawPrompt = @"
$template

---
## SPEC.md
$SpecText

---
## git diff -U3
$CompactDiff
"@

    $budgeted = Invoke-OrchBudgetEnforce -Text $rawPrompt -MaxTokens $Config.token_slasher.max_build_tokens
    $routerRes = Invoke-AgentRole `
        -Config $Config `
        -Role 'critic' `
        -Prompt $budgeted.Text `
        -Mode $Mode `
        -WorkingDirectory $WorkingDirectory `
        -Mock:$Mock `
        -CliRunner $CliRunner

    $verdict = 'REQUEST_CHANGES'
    $approved = $false
    $feedback = ''

    if ($routerRes.Success) {
        $outText = [string]$routerRes.Output
        if ($outText -match '(?im)^\s*VERDICT:\s*APPROVE\b') {
            $verdict = 'APPROVE'
            $approved = $true
            $feedback = $outText.Trim()
        }
        elseif ($outText -match '(?im)^\s*VERDICT:\s*REQUEST_CHANGES\b') {
            $verdict = 'REQUEST_CHANGES'
            $approved = $false
            $feedback = Invoke-OrchLogTrim -LogText $outText -MaxLogLines $Config.token_slasher.max_log_lines
        }
        else {
            # Fail-closed when critic output does not contain an explicit APPROVE verdict
            $verdict = 'REQUEST_CHANGES'
            $approved = $false
            $feedback = Invoke-OrchLogTrim -LogText "Critic did not emit explicit VERDICT: APPROVE.`n$outText" -MaxLogLines $Config.token_slasher.max_log_lines
        }
    }
    else {
        $feedback = 'Critic agent invocation failed across all configured providers (failing closed to REQUEST_CHANGES).'
    }

    return [PSCustomObject]@{
        Approved          = $approved
        Verdict           = $verdict
        Feedback          = $feedback
        SelectedProfile   = $routerRes.SelectedProfile
        FailoverCount     = $routerRes.FailoverCount
        CompressionReport = $budgeted.Report
    }
}

function Invoke-VerifyAndCriticLoop {
    <#
    .SYNOPSIS
        Runs verification + adversarial critic review with retry, regression rollback,
        and checkpoint commits on green attempts.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$WorktreePath,

        [Parameter(Mandatory)]
        [PSCustomObject]$Config,

        [Parameter(Mandatory)]
        [string]$SpecText,

        [Parameter()]
        [string]$RequestedMode = 'gated',

        [Parameter()]
        [AllowNull()]
        [object]$AgentProfile,

        [Parameter()]
        [string]$IssueText = 'Milestone verification loop.',

        [Parameter()]
        [int]$MaxRetries = 3,

        [Parameter()]
        [AllowNull()]
        [string[]]$ChangedFiles,

        [Parameter()]
        [scriptblock]$CheckRunner,

        [Parameter()]
        [scriptblock]$CriticRunner,

        [Parameter()]
        [scriptblock]$OnRetry,

        [Parameter()]
        [switch]$Mock,

        [Parameter()]
        [switch]$SkipCheckpoint
    )

    $history = [System.Collections.Generic.List[object]]::new()
    $checkpoints = [System.Collections.Generic.List[object]]::new()
    $prevFailures = -1
    $rolledBackCount = 0
    $finalVerdict = 'FAILED'
    $lastSafety = $null

    for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
        $verifyParams = @{
            WorktreePath         = $WorktreePath
            Config               = $Config
            RequestedMode        = $RequestedMode
            AgentProfile         = $AgentProfile
            IssueText            = $IssueText
            PreviousFailureCount = $prevFailures
        }
        if ($PSBoundParameters.ContainsKey('ChangedFiles')) {
            $verifyParams['ChangedFiles'] = $ChangedFiles
        }
        if ($null -ne $CheckRunner) {
            $verifyParams['CheckRunner'] = $CheckRunner
        }

        $verifyRes = Invoke-OrchVerifyGate @verifyParams
        $lastSafety = $verifyRes.SafetyDecision
        if ($verifyRes.RolledBack) {
            $rolledBackCount += 1
        }

        if (-not $verifyRes.Passed) {
            $history.Add([PSCustomObject]@{
                    Attempt      = $attempt
                    Stage        = 'VERIFY'
                    Passed       = $false
                    FailureCount = $verifyRes.FailureCount
                    RolledBack   = $verifyRes.RolledBack
                    Feedback     = $verifyRes.SlashedErrors
                })
            $prevFailures = $verifyRes.FailureCount

            if ($attempt -lt $MaxRetries -and $null -ne $OnRetry) {
                $null = & $OnRetry $attempt 'VERIFY' $verifyRes.SlashedErrors
            }
            continue
        }

        $prevFailures = 0
        $diffText = Get-OrchCompactDiff -WorktreePath $WorktreePath
        $criticRes = Invoke-CriticReview `
            -Config $Config `
            -SpecText $SpecText `
            -CompactDiff $diffText `
            -Mode $lastSafety.EffectiveMode `
            -WorkingDirectory $WorktreePath `
            -Mock:$Mock `
            -CliRunner $CriticRunner

        $history.Add([PSCustomObject]@{
                Attempt      = $attempt
                Stage        = 'CRITIC'
                Passed       = $criticRes.Approved
                FailureCount = if ($criticRes.Approved) { 0 } else { 1 }
                RolledBack   = $false
                Feedback     = $criticRes.Feedback
            })

        if ($criticRes.Approved) {
            $finalVerdict = 'APPROVE'
            if (-not $SkipCheckpoint) {
                $cp = New-OrchCheckpoint -WorktreePath $WorktreePath -Label "verify-pass-attempt-$attempt"
                $checkpoints.Add($cp)
            }
            return [PSCustomObject]@{
                Passed          = $true
                Attempts        = $attempt
                FinalVerdict    = $finalVerdict
                SafetyDecision  = $lastSafety
                RolledBackCount = $rolledBackCount
                Checkpoints     = $checkpoints.ToArray()
                History         = $history.ToArray()
            }
        }

        $finalVerdict = $criticRes.Verdict
        if ($attempt -lt $MaxRetries -and $null -ne $OnRetry) {
            $null = & $OnRetry $attempt 'CRITIC' $criticRes.Feedback
        }
    }

    return [PSCustomObject]@{
        Passed          = $false
        Attempts        = $MaxRetries
        FinalVerdict    = $finalVerdict
        SafetyDecision  = $lastSafety
        RolledBackCount = $rolledBackCount
        Checkpoints     = $checkpoints.ToArray()
        History         = $history.ToArray()
    }
}
