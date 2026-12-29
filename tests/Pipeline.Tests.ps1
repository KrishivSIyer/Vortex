BeforeAll {
    $projectRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $projectRoot -ChildPath 'src\JarvisOps.psd1'
    Import-Module -Name $manifestPath -Force
    $script:ProjectRoot = $projectRoot
    $script:Config = Get-OrchConfig -Path (Join-Path -Path $projectRoot -ChildPath 'orchestrator.json')

    function New-PipelineTempRepo {
        param([string]$Path)
        $null = New-Item -Path $Path -ItemType Directory -Force
        $null = New-Item -Path (Join-Path -Path $Path -ChildPath 'src') -ItemType Directory -Force
        $null = New-Item -Path (Join-Path -Path $Path -ChildPath 'prompts') -ItemType Directory -Force
        Copy-Item -Path (Join-Path -Path $script:ProjectRoot -ChildPath 'orchestrator.json') -Destination $Path -Force
        Copy-Item -Path (Join-Path -Path $script:ProjectRoot -ChildPath 'src\*') -Destination (Join-Path -Path $Path -ChildPath 'src') -Recurse -Force
        Copy-Item -Path (Join-Path -Path $script:ProjectRoot -ChildPath 'prompts\*') -Destination (Join-Path -Path $Path -ChildPath 'prompts') -Recurse -Force
        & git -C $Path init | Out-Null
        & git -C $Path config user.email 'test@jarvis-ops.local' | Out-Null
        & git -C $Path config user.name 'JARVIS-Ops Test' | Out-Null
        & git -C $Path config commit.gpgsign false | Out-Null
        & git -C $Path add -A | Out-Null
        & git -C $Path commit -m 'initial commit' | Out-Null
        return $Path
    }
}

Describe 'Phase 8 GitHub Integration (GitHubOps.ps1)' {
    It 'fetches mock issue and skips network PR calls in -Mock mode' {
        $issue = Get-OrchGitHubIssue -TaskId '55' -Mock
        $issue.Number | Should -Be '55'
        $issue.UsedMock | Should -BeTrue
        $issue.Text | Should -Match 'Mock task #55'

        $bodyFile = Join-Path -Path $TestDrive -ChildPath 'body.md'
        Set-Content -Path $bodyFile -Value 'Mock PR body' -Encoding UTF8
        $pr = Publish-OrchPullRequest -TaskId '55' -WorktreePath $TestDrive -Title 'Test PR' -BodyPath $bodyFile -Mock
        $pr.Created | Should -BeTrue
        $pr.UsedMock | Should -BeTrue
        $pr.Url | Should -Be 'mock://pr/task-55'
    }
}

Describe 'Phase 8 End-to-End Pipeline & Parallel Herding (Herder.ps1)' {
    It 'runs a full single-task --mock pipeline producing state.json, metrics.json, and HANDOFF.md' {
        $repo = New-PipelineTempRepo -Path (Join-Path -Path $TestDrive -ChildPath 'single-repo')
        $runsRoot = Join-Path -Path $TestDrive -ChildPath 'single-runs'
        $wtRoot = Join-Path -Path $TestDrive -ChildPath 'single-wt'

        $res = Invoke-OrchTaskPipeline `
            -TaskId '42' `
            -RequestedMode 'gated' `
            -Config $script:Config `
            -RepoRoot $repo `
            -RunsRoot $runsRoot `
            -WorktreeRoot $wtRoot `
            -Mock `
            -Force

        $res.Status | Should -Be 'DONE'
        $res.Phase | Should -Be 'DONE'
        $res.PrUrl | Should -Be 'mock://pr/task-42'

        $taskDir = Join-Path -Path $runsRoot -ChildPath 'task-42'
        Test-Path -Path (Join-Path -Path $taskDir -ChildPath 'state.json') | Should -BeTrue
        Test-Path -Path (Join-Path -Path $taskDir -ChildPath 'metrics.json') | Should -BeTrue
        Test-Path -Path (Join-Path -Path $taskDir -ChildPath 'HANDOFF.md') | Should -BeTrue
        Test-Path -Path (Join-Path -Path $taskDir -ChildPath 'SPEC.md') | Should -BeTrue
        Test-Path -Path (Join-Path -Path $taskDir -ChildPath 'PLAN.md') | Should -BeTrue

        $metrics = Get-Content -Path (Join-Path -Path $taskDir -ChildPath 'metrics.json') -Raw | ConvertFrom-Json
        $metrics.total_cost_usd | Should -Be 0.0
        $metrics.first_pass_verify | Should -BeTrue
        $metrics.percent_saved | Should -BeGreaterOrEqual 60.0
    }

    It 'runs parallel multi-task --mock herd (101, 102) with isolated worktrees and concurrent completion' {
        $repo = New-PipelineTempRepo -Path (Join-Path -Path $TestDrive -ChildPath 'herd-repo')
        $runsRoot = Join-Path -Path $TestDrive -ChildPath 'herd-runs'
        $wtRoot = Join-Path -Path $TestDrive -ChildPath 'herd-wt'

        $results = @(Start-OrchHerd `
                -TaskIds @('101', '102') `
                -Mode 'gated' `
                -Config $script:Config `
                -RepoRoot $repo `
                -RunsRoot $runsRoot `
                -WorktreeRoot $wtRoot `
                -Mock `
                -Force)

        $results.Count | Should -Be 2
        ($results | Where-Object { $_.TaskId -eq '101' }).Status | Should -Be 'DONE'
        ($results | Where-Object { $_.TaskId -eq '102' }).Status | Should -Be 'DONE'
        ($results | Where-Object { $_.TaskId -eq '101' }).BranchName | Should -Be 'orch/task-101'
        ($results | Where-Object { $_.TaskId -eq '102' }).BranchName | Should -Be 'orch/task-102'

        Test-Path -Path (Join-Path -Path $runsRoot -ChildPath 'task-101\metrics.json') | Should -BeTrue
        Test-Path -Path (Join-Path -Path $runsRoot -ChildPath 'task-102\metrics.json') | Should -BeTrue
    }
}

Describe 'Phase 8 Benchmark Scorecard (scripts/Benchmark-Runs.ps1)' {
    It 'aggregates mock run metrics into an accurate Markdown scorecard' {
        $runsDir = Join-Path -Path $TestDrive -ChildPath 'bench-runs'
        $null = New-Item -Path (Join-Path -Path $runsDir -ChildPath 'task-1') -ItemType Directory -Force
        $null = New-Item -Path (Join-Path -Path $runsDir -ChildPath 'task-2') -ItemType Directory -Force

        @{
            task_id           = '1'
            effective_mode    = 'gated'
            status            = 'DONE'
            raw_tokens        = 1000
            slashed_tokens    = 200
            percent_saved     = 80.0
            first_pass_verify = $true
            failovers         = 1
            rollbacks         = 0
            safety_downgrades = 1
            total_cost_usd    = 0.0
        } | ConvertTo-Json | Set-Content -Path (Join-Path -Path $runsDir -ChildPath 'task-1\metrics.json') -Encoding UTF8

        @{
            task_id           = '2'
            effective_mode    = 'auto'
            status            = 'DONE'
            raw_tokens        = 1000
            slashed_tokens    = 400
            percent_saved     = 60.0
            first_pass_verify = $false
            failovers         = 0
            rollbacks         = 1
            safety_downgrades = 0
            total_cost_usd    = 0.0
        } | ConvertTo-Json | Set-Content -Path (Join-Path -Path $runsDir -ChildPath 'task-2\metrics.json') -Encoding UTF8

        $benchScript = Join-Path -Path $script:ProjectRoot -ChildPath 'scripts\Benchmark-Runs.ps1'
        $report = (& $benchScript -RunsRoot $runsDir) -join "`n"

        $report | Should -Match '# JARVIS-Ops Benchmark Scorecard'
        $report | Should -Match '\$0\.00'
        $report | Should -Match 'Average Token Savings \| 70%'
        $report | Should -Match 'First-Pass Verification Rate \| 50%'
        $report | Should -Match 'Failovers Handled \| 1'
        $report | Should -Match 'Rollbacks Triggered \| 1'
        $report | Should -Match 'Safety Downgrades \| 1'
    }
}
