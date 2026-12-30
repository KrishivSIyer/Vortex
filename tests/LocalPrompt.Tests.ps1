BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:OrchPath = Join-Path -Path $script:RepoRoot -ChildPath 'orch.ps1'
    Import-Module (Join-Path -Path $script:RepoRoot -ChildPath 'src\JarvisOps.psd1') -Force
    $script:Config = Get-OrchConfig -Path (Join-Path -Path $script:RepoRoot -ChildPath 'orchestrator.json')
}

Describe 'Local Prompt (--prompt) and Target Repo (--repo) Support' {
    Context 'Initialize-OrchTargetRepo' {
        It 'creates a missing directory, initializes git, and creates an initial commit for worktrees' {
            $tempBase = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("vortex-target-" + [guid]::NewGuid().ToString('N'))
            try {
                $init = Initialize-OrchTargetRepo -RepoPath $tempBase
                $init.Initialized | Should -BeTrue
                $init.CreatedCommit | Should -BeTrue
                Test-Path -Path (Join-Path -Path $tempBase -ChildPath '.git') -PathType Container | Should -BeTrue

                $head = & git -C $tempBase rev-parse --verify HEAD 2>&1
                $LASTEXITCODE | Should -Be 0
                $head | Should -Not -BeNullOrEmpty
            }
            finally {
                if (Test-Path -Path $tempBase) {
                    Remove-Item -Path $tempBase -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Invoke-OrchTaskPipeline with -PromptText and -SkipGitHub' {
        It 'skips GitHub issue/PR calls and targets the provided --repo directory' {
            $tempRepo = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("vortex-local-" + [guid]::NewGuid().ToString('N'))
            $wtRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("vortex-wt-" + [guid]::NewGuid().ToString('N'))
            try {
                $null = Initialize-OrchTargetRepo -RepoPath $tempRepo
                Mock -ModuleName JarvisOps -CommandName Get-OrchGitHubIssue { throw 'Should not call gh issue view' }
                Mock -ModuleName JarvisOps -CommandName Publish-OrchPullRequest { throw 'Should not call gh pr create' }

                $taskId = 'local-20261230-102000'
                $res = Invoke-OrchTaskPipeline `
                    -TaskId $taskId `
                    -PromptText 'Add a clean README explaining setup steps' `
                    -SkipGitHub `
                    -RequestedMode 'gated' `
                    -Config $script:Config `
                    -RepoRoot $tempRepo `
                    -WorktreeRoot $wtRoot `
                    -Mock `
                    -Force

                $res.Status | Should -Be 'DONE'
                $res.IsLocalPrompt | Should -BeTrue
                $res.SkippedGitHub | Should -BeTrue
                $res.PrUrl | Should -Be "local://orch/task-$taskId"
                $res.RepoRoot | Should -Be ([System.IO.Path]::GetFullPath($tempRepo))
                Test-Path -Path $res.WorktreePath -PathType Container | Should -BeTrue

                Should -Invoke -ModuleName JarvisOps -CommandName Get-OrchGitHubIssue -Times 0
                Should -Invoke -ModuleName JarvisOps -CommandName Publish-OrchPullRequest -Times 0
            }
            finally {
                if (Test-Path -Path $wtRoot) {
                    Remove-Item -Path $wtRoot -Recurse -Force -ErrorAction SilentlyContinue
                }
                if (Test-Path -Path $tempRepo) {
                    Remove-Item -Path $tempRepo -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Invoke-OrchVerifyGate non-PowerShell target repos' {
        It 'skips PSScriptAnalyzer and Pester cleanly when target repo has no PowerShell files' {
            $nonPsRepo = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("vortex-js-" + [guid]::NewGuid().ToString('N'))
            try {
                $null = New-Item -Path $nonPsRepo -ItemType Directory -Force
                Set-Content -Path (Join-Path -Path $nonPsRepo -ChildPath 'README.md') -Value '# Hello' -Encoding UTF8

                $res = Invoke-OrchVerifyGate `
                    -WorktreePath $nonPsRepo `
                    -Config $script:Config `
                    -RequestedMode 'gated' `
                    -ChangedFiles @('README.md')

                $res.Passed | Should -BeTrue
                ($res.ChecksSkipped -join '; ') | Should -Match 'PSScriptAnalyzer'
                ($res.ChecksSkipped -join '; ') | Should -Match 'Pester'
            }
            finally {
                if (Test-Path -Path $nonPsRepo) {
                    Remove-Item -Path $nonPsRepo -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Get-OrchCompactDiff untracked files' {
        It 'includes newly created untracked text files so critic reviews greenfield work' {
            $diffRepo = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("vortex-diff-" + [guid]::NewGuid().ToString('N'))
            try {
                $null = Initialize-OrchTargetRepo -RepoPath $diffRepo
                Set-Content -Path (Join-Path -Path $diffRepo -ChildPath 'index.html') -Value "<!DOCTYPE html>`n<form><input required></form>" -Encoding UTF8

                $diff = Get-OrchCompactDiff -WorktreePath $diffRepo
                $diff | Should -Match 'diff --git a/index\.html b/index\.html'
                $diff | Should -Match 'new file mode 100644'
                $diff | Should -Match '\+<!DOCTYPE html>'
                $diff | Should -Match '\+<form><input required></form>'
            }
            finally {
                if (Test-Path -Path $diffRepo) {
                    Remove-Item -Path $diffRepo -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Gated approval pause' {
        It 'stops before build with REJECTED when operator answers n' {
            $tempRepo = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("vortex-reject-" + [guid]::NewGuid().ToString('N'))
            $wtRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("vortex-rwt-" + [guid]::NewGuid().ToString('N'))
            try {
                $null = Initialize-OrchTargetRepo -RepoPath $tempRepo
                $res = Invoke-OrchTaskPipeline `
                    -TaskId 'local-20261230-214500' `
                    -PromptText 'Add navbar' `
                    -SkipGitHub `
                    -RequestedMode 'gated' `
                    -Config $script:Config `
                    -RepoRoot $tempRepo `
                    -WorktreeRoot $wtRoot `
                    -ApprovalPrompt { return 'n' } `
                    -Mock `
                    -Force

                $res.Status | Should -Be 'REJECTED'
                $res.Phase | Should -Be 'REJECTED'
            }
            finally {
                if (Test-Path -Path $wtRoot) {
                    Remove-Item -Path $wtRoot -Recurse -Force -ErrorAction SilentlyContinue
                }
                if (Test-Path -Path $tempRepo) {
                    Remove-Item -Path $tempRepo -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'proceeds to DONE when operator approves with y' {
            $tempRepo = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("vortex-approve-" + [guid]::NewGuid().ToString('N'))
            $wtRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("vortex-awt-" + [guid]::NewGuid().ToString('N'))
            try {
                $null = Initialize-OrchTargetRepo -RepoPath $tempRepo
                $res = Invoke-OrchTaskPipeline `
                    -TaskId 'local-20261230-214501' `
                    -PromptText 'Add navbar' `
                    -SkipGitHub `
                    -RequestedMode 'gated' `
                    -Config $script:Config `
                    -RepoRoot $tempRepo `
                    -WorktreeRoot $wtRoot `
                    -ApprovalPrompt { return 'y' } `
                    -Mock `
                    -Force

                $res.Status | Should -Be 'DONE'
            }
            finally {
                if (Test-Path -Path $wtRoot) {
                    Remove-Item -Path $wtRoot -Recurse -Force -ErrorAction SilentlyContinue
                }
                if (Test-Path -Path $tempRepo) {
                    Remove-Item -Path $tempRepo -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'orch.ps1 CLI validation' {
        It 'rejects combining issue IDs with --prompt' {
            { & $script:OrchPath run 14 --prompt 'Do local work' --mock } | Should -Throw '*Cannot combine issue IDs with --prompt*'
        }
    }
}
