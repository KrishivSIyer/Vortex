BeforeAll {
    $projectRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $projectRoot -ChildPath 'src\JarvisOps.psd1'
    Import-Module -Name $manifestPath -Force

    function New-TempGitRepo {
        param([string]$Path)
        $null = New-Item -Path $Path -ItemType Directory -Force
        & git -C $Path init | Out-Null
        & git -C $Path config user.email 'test@jarvis-ops.local' | Out-Null
        & git -C $Path config user.name 'JARVIS-Ops Test' | Out-Null
        & git -C $Path config commit.gpgsign false | Out-Null
        Set-Content -Path (Join-Path -Path $Path -ChildPath 'README.md') -Value '# Temp Repo' -Encoding UTF8
        & git -C $Path add -A | Out-Null
        & git -C $Path commit -m 'initial commit' | Out-Null
        return $Path
    }
}

Describe 'Phase 2 State Machine (State.ps1)' {
    It 'initializes state.json with required fields under .runs/task-<id>/' {
        $runsRoot = Join-Path -Path $TestDrive -ChildPath 'runs-init'
        $state = Initialize-RunState -TaskId '42' -RequestedMode 'auto' -EffectiveMode 'gated' -RunsRoot $runsRoot

        $statePath = Join-Path -Path $runsRoot -ChildPath 'task-42\state.json'
        Test-Path -Path $statePath | Should -BeTrue
        $state.task_id | Should -Be '42'
        $state.requested_mode | Should -Be 'auto'
        $state.effective_mode | Should -Be 'gated'
        $state.phase | Should -Be 'INTAKE'
        $state.retries | Should -Be 0
        $state.branch_name | Should -Be 'orch/task-42'

        $reloaded = Get-RunState -TaskId '42' -RunsRoot $runsRoot
        $reloaded.task_id | Should -Be '42'
        $reloaded.effective_mode | Should -Be 'gated'
    }

    It 'refuses to overwrite existing state unless -Force is passed' {
        $runsRoot = Join-Path -Path $TestDrive -ChildPath 'runs-dup'
        $null = Initialize-RunState -TaskId '7' -RequestedMode 'gated' -RunsRoot $runsRoot
        { Initialize-RunState -TaskId '7' -RequestedMode 'gated' -RunsRoot $runsRoot } | Should -Throw
        $overwritten = Initialize-RunState -TaskId '7' -RequestedMode 'guided' -RunsRoot $runsRoot -Force
        $overwritten.requested_mode | Should -Be 'guided'
    }

    It 'throws when reading missing state file' {
        $runsRoot = Join-Path -Path $TestDrive -ChildPath 'runs-missing'
        { Get-RunState -TaskId '999' -RunsRoot $runsRoot } | Should -Throw
    }

    It 'updates phase, milestone, retries, token metrics, checkpoints, and downgrades' {
        $runsRoot = Join-Path -Path $TestDrive -ChildPath 'runs-update'
        $null = Initialize-RunState -TaskId '15' -RequestedMode 'auto' -RunsRoot $runsRoot

        $updated = Update-RunState -TaskId '15' `
            -Phase 'BUILD' `
            -EffectiveMode 'gated' `
            -CurrentMilestone 'M1' `
            -Retries 1 `
            -TokenMetrics @{ raw_tokens = 1000; slashed_tokens = 300; percent_saved = 70.0 } `
            -AddCheckpoint @{ label = 'M1 green'; commit = 'abc1234'; timestamp = '2026-12-29T00:00:00Z' } `
            -AddSafetyDowngrade 'Sensitive path touched' `
            -RunsRoot $runsRoot

        $updated.phase | Should -Be 'BUILD'
        $updated.effective_mode | Should -Be 'gated'
        $updated.current_milestone | Should -Be 'M1'
        $updated.retries | Should -Be 1
        $updated.token_metrics.percent_saved | Should -Be 70.0
        $updated.checkpoints.Count | Should -Be 1
        $updated.checkpoints[0].label | Should -Be 'M1 green'
        $updated.safety_downgrades.Count | Should -Be 1

        $reloaded = Get-RunState -TaskId '15' -RunsRoot $runsRoot
        $reloaded.phase | Should -Be 'BUILD'
        $reloaded.retries | Should -Be 1
        $reloaded.checkpoints[0].commit | Should -Be 'abc1234'
    }

    It 'rejects invalid phase transitions' {
        $runsRoot = Join-Path -Path $TestDrive -ChildPath 'runs-badphase'
        $null = Initialize-RunState -TaskId '3' -RequestedMode 'gated' -RunsRoot $runsRoot
        { Update-RunState -TaskId '3' -Phase 'NOT_A_PHASE' -RunsRoot $runsRoot } | Should -Throw
    }
}

Describe 'Phase 2 Git Worktrees, Checkpoints & Rollback (GitOps.ps1)' {
    It 'creates an isolated worktree, tracks diffs, checkpoints, rolls back, and cleans up' {
        $repoPath = New-TempGitRepo -Path (Join-Path -Path $TestDrive -ChildPath 'repo')
        $wtRoot = Join-Path -Path $TestDrive -ChildPath 'worktrees'

        $wt = New-OrchWorktree -TaskId '12' -RepoRoot $repoPath -WorktreeRoot $wtRoot
        $wt.BranchName | Should -Be 'orch/task-12'
        Test-Path -Path $wt.WorktreePath | Should -BeTrue

        # Modify tracked file and add untracked file
        Set-Content -Path (Join-Path -Path $wt.WorktreePath -ChildPath 'README.md') -Value "# Temp Repo`nUpdated" -Encoding UTF8
        Set-Content -Path (Join-Path -Path $wt.WorktreePath -ChildPath 'feature.ps1') -Value 'function Get-Demo { "ok" }' -Encoding UTF8

        $changed = Get-OrchChangedFiles -WorktreePath $wt.WorktreePath
        $changed | Should -Contain 'README.md'
        $changed | Should -Contain 'feature.ps1'

        $diff = Get-OrchCompactDiff -WorktreePath $wt.WorktreePath
        $diff | Should -Match '\+Updated'

        # Create green checkpoint
        $cp1 = New-OrchCheckpoint -WorktreePath $wt.WorktreePath -Label 'M1 feature added'
        $cp1.Created | Should -BeTrue
        $cp1.Commit | Should -Not -BeNullOrEmpty

        # Second checkpoint when clean is a no-op
        $cpNoop = New-OrchCheckpoint -WorktreePath $wt.WorktreePath -Label 'noop'
        $cpNoop.Created | Should -BeFalse
        $cpNoop.Commit | Should -Be $cp1.Commit

        # Simulate regressive retry (bad edit + stray untracked file)
        Set-Content -Path (Join-Path -Path $wt.WorktreePath -ChildPath 'feature.ps1') -Value 'BROKEN SYNTAX {' -Encoding UTF8
        $strayFile = Join-Path -Path $wt.WorktreePath -ChildPath 'bad_temp.ps1'
        Set-Content -Path $strayFile -Value 'junk' -Encoding UTF8

        $rollback = Invoke-OrchRollback -WorktreePath $wt.WorktreePath
        $rollback.RolledBack | Should -BeTrue
        $rollback.Commit | Should -Be $cp1.Commit
        (Get-Content -Path (Join-Path -Path $wt.WorktreePath -ChildPath 'feature.ps1') -Raw).Trim() | Should -Be 'function Get-Demo { "ok" }'
        Test-Path -Path $strayFile | Should -BeFalse

        # Clean up worktree and branch
        Remove-OrchWorktree -TaskId '12' -RepoRoot $repoPath -WorktreeRoot $wtRoot -DeleteBranch -Force
        Test-Path -Path $wt.WorktreePath | Should -BeFalse
    }
}
