#Requires -Version 5.1
<#
.SYNOPSIS
    End-to-end 9-stage task pipeline and parallel herdr-style ThreadJob runner.
#>

function Write-OrchHandoffArtifact {
    <#
    .SYNOPSIS
        Writes a concise HANDOFF.md summary for a completed task run.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$TaskDir,

        [Parameter(Mandatory)]
        [PSCustomObject]$Summary
    )

    $downgradesText = if ($Summary.SafetyDowngrades.Count -gt 0) {
        $Summary.SafetyDowngrades -join '; '
    }
    else {
        'None'
    }

    $content = @"
# HANDOFF — Task $($Summary.TaskId)

- **Mode:** ``$($Summary.RequestedMode)`` (effective: ``$($Summary.EffectiveMode)``)
- **Agent Profile:** ``$($Summary.SelectedProfile)``
- **Branch / Worktree:** ``$($Summary.BranchName)``
- **Status:** ``$($Summary.Status)``

## Summary
- Spec, Plan, Milestone Build, Verification Gate, and Adversarial Critic completed.
- Verdict: ``$($Summary.FinalVerdict)``

## Token Efficiency & Safety
- **Raw vs. Slashed Tokens:** ``$($Summary.RawTokens)`` -> ``$($Summary.SlashedTokens)`` (``$($Summary.PercentSaved)%`` saved)
- **First-Pass Verify:** ``$($Summary.FirstPassVerify)``
- **Failovers Handled:** ``$($Summary.Failovers)``
- **Rollbacks Triggered:** ``$($Summary.Rollbacks)``
- **Safety Downgrades:** $downgradesText
- **Total Cost:** ```$0.00``
"@

    $handoffPath = Join-Path -Path $TaskDir -ChildPath 'HANDOFF.md'
    Set-Content -Path $handoffPath -Value $content -Encoding UTF8
    return $handoffPath
}

function Invoke-OrchTaskPipeline {
    <#
    .SYNOPSIS
        Executes the full 9-stage JARVIS-Ops pipeline for a single task ID:
        Intake -> Worktree -> Safety Gate -> Token Slasher -> Spec -> Plan ->
        Build/Verify/Critic Loop -> HANDOFF.md + metrics.json -> PR + TTS alert.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TaskId,

        [Parameter()]
        [string]$RequestedMode = 'gated',

        [Parameter()]
        [PSCustomObject]$Config,

        [Parameter()]
        [string]$RepoRoot = (Get-Location).Path,

        [Parameter()]
        [string]$RunsRoot,

        [Parameter()]
        [string]$WorktreeRoot,

        [Parameter()]
        [string]$PromptText = '',

        [Parameter()]
        [switch]$SkipGitHub,

        [Parameter()]
        [switch]$Mock,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$SkipWorktreeCleanup,

        [Parameter()]
        [scriptblock]$ApprovalPrompt
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    if ($null -eq $Config) {
        $Config = Get-OrchConfig
    }
    if ([string]::IsNullOrWhiteSpace($RunsRoot)) {
        $RunsRoot = Join-Path -Path $RepoRoot -ChildPath '.runs'
    }
    if ([string]::IsNullOrWhiteSpace($WorktreeRoot)) {
        $WorktreeRoot = [string]$Config.general.worktree_root
    }

    $taskDir = Join-Path -Path $RunsRoot -ChildPath "task-$TaskId"
    if (-not (Test-Path -Path $taskDir -PathType Container)) {
        $null = New-Item -Path $taskDir -ItemType Directory -Force
    }

    $isLocalPrompt = (-not [string]::IsNullOrWhiteSpace($PromptText)) -or $SkipGitHub.IsPresent
    $createdWorktree = $false
    $branchName = "orch/task-$TaskId"
    $worktreePath = ''
    $effectiveMode = $RequestedMode
    $selectedProfile = ''
    $failoverTotal = 0
    $rollbackTotal = 0
    $downgradeReasons = [System.Collections.Generic.List[string]]::new()

    try {
        # 1. Intake
        $issue = if ($isLocalPrompt) {
            $firstLine = ($PromptText -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1)
            if ([string]::IsNullOrWhiteSpace($firstLine)) {
                $firstLine = "Local task $TaskId"
            }
            $localTitle = if ($firstLine.Length -gt 72) { $firstLine.Substring(0, 72).Trim() } else { $firstLine.Trim() }
            [PSCustomObject]@{
                Number   = $TaskId
                Title    = $localTitle
                Body     = $PromptText
                Labels   = @('local')
                Text     = "$localTitle`n`n$PromptText`nLabels: local"
                UsedMock = $Mock.IsPresent
            }
        }
        else {
            Get-OrchGitHubIssue -TaskId $TaskId -Mock:$Mock
        }

        # 2. Isolated Git Worktree
        $resolvedWtRoot = if ([System.IO.Path]::IsPathRooted($WorktreeRoot)) {
            $WorktreeRoot
        }
        else {
            [System.IO.Path]::GetFullPath((Join-Path -Path $RepoRoot -ChildPath $WorktreeRoot))
        }
        $expectedWtPath = Join-Path -Path $resolvedWtRoot -ChildPath "task-$TaskId"
        if ((Test-Path -Path $expectedWtPath) -and $Force) {
            Remove-OrchWorktree -TaskId $TaskId -RepoRoot $RepoRoot -WorktreeRoot $WorktreeRoot -DeleteBranch -Force
        }

        if (-not (Test-Path -Path $expectedWtPath)) {
            $wt = New-OrchWorktree -TaskId $TaskId -RepoRoot $RepoRoot -WorktreeRoot $WorktreeRoot
            $worktreePath = $wt.WorktreePath
            $branchName = $wt.BranchName
            $createdWorktree = $true
        }
        else {
            $worktreePath = $expectedWtPath
        }

        $null = Initialize-RunState `
            -TaskId $TaskId `
            -RequestedMode $RequestedMode `
            -EffectiveMode $RequestedMode `
            -Phase 'INTAKE' `
            -WorktreePath $worktreePath `
            -BranchName $branchName `
            -RunsRoot $RunsRoot `
            -Force:$Force

        # 3. Fail-Closed Safety & Trust Gate
        $primaryBuilder = @($Config.agents.roles.builder)[0]
        $agentProfile = $Config.agents.profiles.$primaryBuilder
        $safety = Test-OrchSafety -RequestedMode $RequestedMode -AgentProfile $agentProfile -IssueText $issue.Text -ChangedFiles @()
        $effectiveMode = $safety.EffectiveMode

        if ($safety.Downgraded) {
            foreach ($reason in $safety.Reasons) {
                $downgradeReasons.Add($reason)
                $null = Update-RunState -TaskId $TaskId -EffectiveMode $effectiveMode -AddSafetyDowngrade $reason -RunsRoot $RunsRoot
            }
            $null = Send-JarvisAlert -EventName 'safety_downgrade' -Config $Config -Mock:$Mock
        }

        # 4. Token Slasher Repo Map
        $srcDir = Join-Path -Path $worktreePath -ChildPath 'src'
        $scanRoot = if (Test-Path -Path $srcDir -PathType Container) { $srcDir } else { $worktreePath }
        $rawSource = (Get-ChildItem -Path $scanRoot -Recurse -File -Include '*.ps1', '*.psm1', '*.py', '*.js', '*.ts', '*.cs' -ErrorAction SilentlyContinue |
            ForEach-Object { Get-Content -Path $_.FullName -Raw -Encoding UTF8 }) -join "`n"
        $repoMap = Get-OrchRepoMap -RootPath $scanRoot -ExcludeGlobs @($Config.token_slasher.exclude_globs)
        $budgetedSpecCtx = Invoke-OrchBudgetEnforce `
            -Text $repoMap `
            -MaxTokens ([int]$Config.token_slasher.max_spec_tokens) `
            -RawReferenceText $rawSource
        $tokenReport = $budgetedSpecCtx.Report

        $null = Update-RunState -TaskId $TaskId -Phase 'SPEC' -TokenMetrics @{
            raw_tokens     = $tokenReport.RawTokens
            slashed_tokens = $tokenReport.SlashedTokens
            percent_saved  = $tokenReport.PercentSaved
        } -RunsRoot $RunsRoot

        # 5. Spec Generation (+ alert)
        $specPrompt = "$(Get-AgentPromptTemplate -Role 'spec')`n`n## Issue`n$($issue.Text)`n`n## Repo Map`n$($budgetedSpecCtx.Text)"
        $specRes = Invoke-AgentRole -Config $Config -Role 'spec' -Prompt $specPrompt -Mode $effectiveMode -WorkingDirectory $worktreePath -Mock:$Mock
        $failoverTotal += $specRes.FailoverCount
        $specAgentNote = if ($specRes.UsedFallback) { " (fallback after $($specRes.FailoverCount) failover(s))" } else { '' }
        [Console]::Out.WriteLine("[STAGE:spec] Agent: $($specRes.SelectedProfile)$specAgentNote")
        [Console]::Out.Flush()
        $specPath = Join-Path -Path $taskDir -ChildPath 'SPEC.md'
        Set-Content -Path $specPath -Value $specRes.Output -Encoding UTF8

        # 6. Plan Generation (+ alert)
        $null = Update-RunState -TaskId $TaskId -Phase 'PLAN' -RunsRoot $RunsRoot
        $planPrompt = "$(Get-AgentPromptTemplate -Role 'planner')`n`n## SPEC.md`n$($specRes.Output)"
        $planRes = Invoke-AgentRole -Config $Config -Role 'planner' -Prompt $planPrompt -Mode $effectiveMode -WorkingDirectory $worktreePath -Mock:$Mock
        $failoverTotal += $planRes.FailoverCount
        $planAgentNote = if ($planRes.UsedFallback) { " (fallback after $($planRes.FailoverCount) failover(s))" } else { '' }
        [Console]::Out.WriteLine("[STAGE:plan] Agent: $($planRes.SelectedProfile)$planAgentNote")
        [Console]::Out.Flush()
        $planPath = Join-Path -Path $taskDir -ChildPath 'PLAN.md'
        Set-Content -Path $planPath -Value $planRes.Output -Encoding UTF8
        $null = Send-JarvisAlert -EventName 'plan_ready' -Message "Plan ready for task $TaskId." -Config $Config -Mock:$Mock

        # 6b. Gated Approval Pause (streams prompt to stdout for Web UI Approve/Reject or CLI y/n)
        $shouldPauseForApproval = ($effectiveMode -eq 'gated') -and ((-not $Mock) -or ($null -ne $ApprovalPrompt))
        if ($shouldPauseForApproval) {
            $null = Update-RunState -TaskId $TaskId -Phase 'APPROVAL' -RunsRoot $RunsRoot
            $planPreview = ($planRes.Output -split '\r?\n' | Select-Object -First 80) -join [Environment]::NewLine
            [Console]::Out.WriteLine("=== PLAN READY FOR TASK $TaskId ===")
            if (-not [string]::IsNullOrWhiteSpace($planPreview)) {
                [Console]::Out.WriteLine($planPreview)
            }
            [Console]::Out.WriteLine('Awaiting approval [y/n]:')
            [Console]::Out.Flush()

            $rawDecision = if ($null -ne $ApprovalPrompt) {
                & $ApprovalPrompt $TaskId $planRes.Output
            }
            else {
                [Console]::In.ReadLine()
            }
            $decision = if ($null -eq $rawDecision) { '' } else { ([string]$rawDecision).Trim().ToLowerInvariant() }

            if ($decision -notin @('y', 'yes')) {
                $stopwatch.Stop()
                [Console]::Out.WriteLine("Plan rejected by operator for task $TaskId. Stopping before build.")
                [Console]::Out.Flush()
                $null = Update-RunState -TaskId $TaskId -Phase 'REJECTED' -RunsRoot $RunsRoot
                return [PSCustomObject]@{
                    TaskId         = $TaskId
                    Mode           = $effectiveMode
                    Phase          = 'REJECTED'
                    Milestone      = ''
                    TokensSavedPct = $tokenReport.PercentSaved
                    Status         = 'REJECTED'
                    PrUrl          = ''
                    WorktreePath   = $worktreePath
                    BranchName     = $branchName
                    HandoffPath    = ''
                    MetricsPath    = ''
                    IsLocalPrompt  = $isLocalPrompt
                    SkippedGitHub  = $isLocalPrompt
                    RepoRoot       = $RepoRoot
                    Error          = 'Rejected at approval gate.'
                }
            }

            [Console]::Out.WriteLine("Plan approved by operator for task $TaskId. Starting build...")
            [Console]::Out.Flush()
        }

        # 7. Milestone Build + Adversarial Critic & Verify Gate
        $null = Update-RunState -TaskId $TaskId -Phase 'BUILD' -CurrentMilestone 'M1' -RunsRoot $RunsRoot
        $buildPrompt = "$(Get-AgentPromptTemplate -Role 'builder')`n`n## PLAN.md`n$($planRes.Output)"
        $buildRes = Invoke-AgentRole -Config $Config -Role 'builder' -Prompt $buildPrompt -Mode $effectiveMode -WorkingDirectory $worktreePath -Mock:$Mock
        $selectedProfile = $buildRes.SelectedProfile
        $failoverTotal += $buildRes.FailoverCount
        $buildAgentNote = if ($buildRes.UsedFallback) { " (fallback after $($buildRes.FailoverCount) failover(s))" } else { '' }
        [Console]::Out.WriteLine("[STAGE:builder] Agent: $selectedProfile$buildAgentNote")
        if ($buildRes.UsedFallback) {
            foreach ($att in @($buildRes.Attempts)) {
                if (-not $att.Success) {
                    [Console]::Out.WriteLine("[STAGE:builder] Failover from $($att.ProfileName) (exit $($att.ExitCode)): $($att.Error)")
                }
            }
        }
        [Console]::Out.Flush()

        $null = Update-RunState -TaskId $TaskId -Phase 'VERIFY' -RunsRoot $RunsRoot
        $retryBuilder = {
            param($attempt, $stage, $feedback)
            $retryPrompt = "$(Get-AgentPromptTemplate -Role 'builder')`n`n## Retry Feedback (Attempt $attempt - $stage)`nAddress every issue below in the existing files in this worktree:`n$feedback`n`n## PLAN.md`n$($planRes.Output)"
            $null = Invoke-AgentRole -Config $Config -Role 'builder' -Prompt $retryPrompt -Mode $effectiveMode -WorkingDirectory $worktreePath -Mock:$Mock
        }

        $loopParams = @{
            WorktreePath   = $worktreePath
            Config         = $Config
            SpecText       = $specRes.Output
            RequestedMode  = $effectiveMode
            AgentProfile   = $agentProfile
            IssueText      = $issue.Text
            MaxRetries     = [int]$Config.general.max_retries_per_milestone
            OnRetry        = $retryBuilder
            Mock           = $Mock
            SkipCheckpoint = $Mock
        }
        if ($Mock) {
            $loopParams['ChangedFiles'] = @('src/MockFeature.ps1')
            $loopParams['CheckRunner'] = {
                return [PSCustomObject]@{ Passed = $true; FailureCount = 0; RawErrors = '' }
            }
        }

        $loopRes = Invoke-VerifyAndCriticLoop @loopParams
        $rollbackTotal += $loopRes.RolledBackCount
        if ($loopRes.SafetyDecision -and $loopRes.SafetyDecision.Downgraded) {
            $effectiveMode = $loopRes.SafetyDecision.EffectiveMode
            foreach ($reason in $loopRes.SafetyDecision.Reasons) {
                $downgradeReasons.Add($reason)
            }
        }

        $firstPassVerify = ($loopRes.Passed -and $loopRes.Attempts -eq 1)
        $status = if ($loopRes.Passed) { 'DONE' } else { 'FAILED' }
        $stopwatch.Stop()

        # 8. Handoff & Metrics
        $null = Update-RunState -TaskId $TaskId -Phase 'HANDOFF' -Retries ($loopRes.Attempts - 1) -RunsRoot $RunsRoot
        $summaryObj = [PSCustomObject]@{
            TaskId           = $TaskId
            RequestedMode    = $RequestedMode
            EffectiveMode    = $effectiveMode
            SelectedProfile  = $selectedProfile
            BranchName       = $branchName
            Status           = $status
            FinalVerdict     = $loopRes.FinalVerdict
            RawTokens        = $tokenReport.RawTokens
            SlashedTokens    = $tokenReport.SlashedTokens
            PercentSaved     = $tokenReport.PercentSaved
            FirstPassVerify  = $firstPassVerify
            Attempts         = $loopRes.Attempts
            Failovers        = $failoverTotal
            Rollbacks        = $rollbackTotal
            SafetyDowngrades = $downgradeReasons.ToArray()
        }
        $handoffPath = Write-OrchHandoffArtifact -TaskDir $taskDir -Summary $summaryObj

        $metrics = [PSCustomObject]@{
            task_id           = $TaskId
            requested_mode    = $RequestedMode
            effective_mode    = $effectiveMode
            status            = $status
            duration_seconds  = [math]::Round($stopwatch.Elapsed.TotalSeconds, 2)
            raw_tokens        = $tokenReport.RawTokens
            slashed_tokens    = $tokenReport.SlashedTokens
            percent_saved     = $tokenReport.PercentSaved
            first_pass_verify = $firstPassVerify
            attempts          = $loopRes.Attempts
            failovers         = $failoverTotal
            rollbacks         = $rollbackTotal
            safety_downgrades = $downgradeReasons.Count
            total_cost_usd    = 0.0
            timestamp         = [DateTime]::UtcNow.ToString('o')
        }
        $metricsPath = Join-Path -Path $taskDir -ChildPath 'metrics.json'
        Set-Content -Path $metricsPath -Value ($metrics | ConvertTo-Json -Depth 6) -Encoding UTF8

        # 9. PR Creation (skipped for local --prompt runs) + TTS Alert
        $pr = if ($isLocalPrompt) {
            [PSCustomObject]@{
                Created    = $false
                Url        = "local://$branchName"
                Title      = $issue.Title
                BranchName = $branchName
                UsedMock   = $Mock.IsPresent
            }
        }
        else {
            Publish-OrchPullRequest `
                -TaskId $TaskId `
                -WorktreePath $worktreePath `
                -Title $issue.Title `
                -BodyPath $handoffPath `
                -BranchName $branchName `
                -Mock:$Mock
        }

        $null = Update-RunState -TaskId $TaskId -Phase $status -RunsRoot $RunsRoot
        if ($loopRes.Passed) {
            $readyMsg = if ($isLocalPrompt) { "Local branch $branchName ready for task $TaskId." } else { "Pull request ready for task $TaskId." }
            $null = Send-JarvisAlert -EventName 'pr_ready' -Message $readyMsg -Config $Config -Mock:$Mock
        }
        else {
            $null = Send-JarvisAlert -EventName 'verify_failed' -Message "Verification failed for task $TaskId." -Config $Config -Mock:$Mock
        }

        if ($createdWorktree -and $Mock -and -not $SkipWorktreeCleanup -and -not $isLocalPrompt) {
            Remove-OrchWorktree -TaskId $TaskId -RepoRoot $RepoRoot -WorktreeRoot $WorktreeRoot -DeleteBranch -Force
        }

        return [PSCustomObject]@{
            TaskId         = $TaskId
            Mode           = $effectiveMode
            Phase          = $status
            Milestone      = 'M1'
            TokensSavedPct = $tokenReport.PercentSaved
            Status         = $status
            PrUrl          = $pr.Url
            WorktreePath   = $worktreePath
            BranchName     = $branchName
            HandoffPath    = $handoffPath
            MetricsPath    = $metricsPath
            IsLocalPrompt  = $isLocalPrompt
            SkippedGitHub  = $isLocalPrompt
            RepoRoot       = $RepoRoot
            Error          = ''
        }
    }
    catch {
        $stopwatch.Stop()
        $errMsg = $_.Exception.Message
        if (Test-Path -Path (Join-Path -Path $taskDir -ChildPath 'state.json')) {
            try {
                $null = Update-RunState -TaskId $TaskId -Phase 'FAILED' -RunsRoot $RunsRoot
            }
            catch {
                $null = $_
            }
        }
        try {
            $null = Send-JarvisAlert -EventName 'task_error' -Message "Task $TaskId failed." -Config $Config -Mock:$Mock
        }
        catch {
            $null = $_
        }
        return [PSCustomObject]@{
            TaskId         = $TaskId
            Mode           = $effectiveMode
            Phase          = 'FAILED'
            Milestone      = ''
            TokensSavedPct = 0.0
            Status         = 'FAILED'
            PrUrl          = ''
            WorktreePath   = $worktreePath
            BranchName     = $branchName
            HandoffPath    = ''
            MetricsPath    = ''
            Error          = $errMsg
        }
    }
}

function Start-OrchHerd {
    <#
    .SYNOPSIS
        Executes multiple tasks concurrently in isolated Git worktrees using Start-ThreadJob
        with -ThrottleLimit capped by max_parallel_tasks.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [string[]]$TaskIds,

        [Parameter()]
        [string]$Mode = 'gated',

        [Parameter()]
        [PSCustomObject]$Config,

        [Parameter()]
        [string]$RepoRoot = (Get-Location).Path,

        [Parameter()]
        [string]$RunsRoot,

        [Parameter()]
        [string]$WorktreeRoot,

        [Parameter()]
        [switch]$Mock,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$SkipWorktreeCleanup
    )

    if ($null -eq $Config) {
        $Config = Get-OrchConfig
    }
    if ([string]::IsNullOrWhiteSpace($RunsRoot)) {
        $RunsRoot = Join-Path -Path $RepoRoot -ChildPath '.runs'
    }
    if ([string]::IsNullOrWhiteSpace($WorktreeRoot)) {
        $WorktreeRoot = [string]$Config.general.worktree_root
    }

    if (-not $PSCmdlet.ShouldProcess(($TaskIds -join ', '), "Run parallel task herd in '$Mode' mode")) {
        return @()
    }

    $manifestPath = Join-Path -Path $RepoRoot -ChildPath 'src\JarvisOps.psd1'
    $throttle = [int]$Config.general.max_parallel_tasks
    $useThreadJobs = ($TaskIds.Count -gt 1) -and ($null -ne (Get-Command -Name 'Start-ThreadJob' -ErrorAction SilentlyContinue))

    $results = [System.Collections.Generic.List[object]]::new()

    if ($useThreadJobs) {
        # Pre-create isolated worktrees sequentially to prevent concurrent git lock contention
        $createdIds = [System.Collections.Generic.List[string]]::new()
        $resolvedWtRoot = if ([System.IO.Path]::IsPathRooted($WorktreeRoot)) {
            $WorktreeRoot
        }
        else {
            [System.IO.Path]::GetFullPath((Join-Path -Path $RepoRoot -ChildPath $WorktreeRoot))
        }
        foreach ($id in $TaskIds) {
            $wtPath = Join-Path -Path $resolvedWtRoot -ChildPath "task-$id"
            if ((Test-Path -Path $wtPath) -and $Force) {
                Remove-OrchWorktree -TaskId $id -RepoRoot $RepoRoot -WorktreeRoot $WorktreeRoot -DeleteBranch -Force
            }
            if (-not (Test-Path -Path $wtPath)) {
                $null = New-OrchWorktree -TaskId $id -RepoRoot $RepoRoot -WorktreeRoot $WorktreeRoot
                $createdIds.Add($id)
            }
        }

        $jobs = [System.Collections.Generic.List[object]]::new()
        $worker = {
            param($Manifest, $Id, $RunMode, $Root, $Runs, $WtRoot, $IsMock)
            Import-Module -Name $Manifest -Force
            $cfg = Get-OrchConfig -Path (Join-Path -Path $Root -ChildPath 'orchestrator.json')
            Invoke-OrchTaskPipeline `
                -TaskId $Id `
                -RequestedMode $RunMode `
                -Config $cfg `
                -RepoRoot $Root `
                -RunsRoot $Runs `
                -WorktreeRoot $WtRoot `
                -Mock:$IsMock `
                -Force:$false `
                -SkipWorktreeCleanup:$true
        }

        foreach ($id in $TaskIds) {
            $job = Start-ThreadJob -ThrottleLimit $throttle -ScriptBlock $worker -ArgumentList @(
                $manifestPath, $id, $Mode, $RepoRoot, $RunsRoot, $WorktreeRoot, $Mock.IsPresent
            )
            $jobs.Add($job)
        }

        $null = Wait-Job -Job $jobs
        foreach ($job in $jobs) {
            $received = @(Receive-Job -Job $job -ErrorAction SilentlyContinue)
            foreach ($item in $received) {
                if ($null -ne $item -and $item.PSObject.Properties.Name -contains 'TaskId') {
                    $results.Add($item)
                }
            }
            Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
        }

        if ($Mock -and -not $SkipWorktreeCleanup) {
            foreach ($id in $createdIds) {
                Remove-OrchWorktree -TaskId $id -RepoRoot $RepoRoot -WorktreeRoot $WorktreeRoot -DeleteBranch -Force
            }
        }
    }
    else {
        foreach ($id in $TaskIds) {
            $res = Invoke-OrchTaskPipeline `
                -TaskId $id `
                -RequestedMode $Mode `
                -Config $Config `
                -RepoRoot $RepoRoot `
                -RunsRoot $RunsRoot `
                -WorktreeRoot $WorktreeRoot `
                -Mock:$Mock `
                -Force:$Force `
                -SkipWorktreeCleanup:$SkipWorktreeCleanup
            $results.Add($res)
        }
    }

    return $results.ToArray()
}
