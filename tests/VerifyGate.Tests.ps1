BeforeAll {
    $projectRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $projectRoot -ChildPath 'src\JarvisOps.psd1'
    Import-Module -Name $manifestPath -Force
    $script:Config = Get-OrchConfig -Path (Join-Path -Path $projectRoot -ChildPath 'orchestrator.json')

    function New-VerifyTempRepo {
        param([string]$Path)
        $null = New-Item -Path $Path -ItemType Directory -Force
        & git -C $Path init | Out-Null
        & git -C $Path config user.email 'test@jarvis-ops.local' | Out-Null
        & git -C $Path config user.name 'JARVIS-Ops Test' | Out-Null
        & git -C $Path config commit.gpgsign false | Out-Null
        Set-Content -Path (Join-Path -Path $Path -ChildPath 'app.ps1') -Value 'function Get-App { "v1" }' -Encoding UTF8
        & git -C $Path add -A | Out-Null
        & git -C $Path commit -m 'initial commit' | Out-Null
        return $Path
    }
}

Describe 'Phase 6 Change-Aware Verification Gate & Safety Audit' {
    It 'skips PSScriptAnalyzer and Pester when only documentation files changed' {
        $res = Invoke-OrchVerifyGate `
            -WorktreePath $TestDrive `
            -Config $script:Config `
            -RequestedMode 'auto' `
            -IssueText 'Update README docs.' `
            -ChangedFiles @('README.md', 'docs/guide.md') `
            -CheckRunner { param($wt, $f) throw 'Should not run code checks for docs-only diff' }

        $res.Passed | Should -BeTrue
        $res.ChecksRun.Count | Should -Be 0
        $res.ChecksSkipped.Count | Should -Be 2
        $res.SafetyDecision.EffectiveMode | Should -Be 'auto'
    }

    It 'downgrades auto to gated on post-build diff touching a sensitive file' {
        $res = Invoke-OrchVerifyGate `
            -WorktreePath $TestDrive `
            -Config $script:Config `
            -RequestedMode 'auto' `
            -IssueText 'Simple UI formatting change.' `
            -ChangedFiles @('src/auth/login.ps1', 'orchestrator.json') `
            -CheckRunner { param($wt, $f) return [PSCustomObject]@{ Passed = $true; FailureCount = 0; RawErrors = '' } }

        $res.Passed | Should -BeTrue
        $res.SafetyDecision.EffectiveMode | Should -Be 'gated'
        $res.SafetyDecision.Downgraded | Should -BeTrue
        $res.SafetyDecision.SensitiveMatches.Count | Should -BeGreaterThan 0
    }

    It 'trims failure logs and auto-rolls back when a retry regresses (more failures)' {
        $repoPath = New-VerifyTempRepo -Path (Join-Path -Path $TestDrive -ChildPath 'rollback-repo')
        $cp = New-OrchCheckpoint -WorktreePath $repoPath -Label 'baseline'

        # Introduce regressive edit and stray file
        Set-Content -Path (Join-Path -Path $repoPath -ChildPath 'app.ps1') -Value 'BROKEN SYNTAX {' -Encoding UTF8
        $stray = Join-Path -Path $repoPath -ChildPath 'temp_junk.ps1'
        Set-Content -Path $stray -Value 'bad' -Encoding UTF8

        $verboseErrors = ((1..30) | ForEach-Object { "[+] passing noise $_" }) + @('ERROR: Test A failed', 'ERROR: Test B failed', 'ERROR: Test C failed')
        $res = Invoke-OrchVerifyGate `
            -WorktreePath $repoPath `
            -Config $script:Config `
            -RequestedMode 'gated' `
            -ChangedFiles @('app.ps1') `
            -PreviousFailureCount 1 `
            -CheckRunner {
                param($wt, $f)
                return [PSCustomObject]@{ Passed = $false; FailureCount = 3; RawErrors = ($verboseErrors -join "`n") }
            }

        $res.Passed | Should -BeFalse
        $res.FailureCount | Should -Be 3
        $res.RolledBack | Should -BeTrue
        $res.RollbackCommit | Should -Be $cp.Commit
        $res.SlashedErrors | Should -Not -Match '\[\+\]'
        $res.SlashedErrors | Should -Match 'ERROR: Test A failed'
        (Get-Content -Path (Join-Path -Path $repoPath -ChildPath 'app.ps1') -Raw).Trim() | Should -Be 'function Get-App { "v1" }'
        Test-Path -Path $stray | Should -BeFalse
    }
}

Describe 'Phase 6 Adversarial Critic Review & Retry Loop' {
    It 'passes verification and critic review with VERDICT: APPROVE and creates checkpoint' {
        $repoPath = New-VerifyTempRepo -Path (Join-Path -Path $TestDrive -ChildPath 'approve-repo')
        Set-Content -Path (Join-Path -Path $repoPath -ChildPath 'app.ps1') -Value 'function Get-App { "v2" }' -Encoding UTF8

        $loop = Invoke-VerifyAndCriticLoop `
            -WorktreePath $repoPath `
            -Config $script:Config `
            -SpecText '## Goal`nReturn v2 from Get-App.' `
            -RequestedMode 'gated' `
            -ChangedFiles @('app.ps1') `
            -CheckRunner { param($wt, $f) return [PSCustomObject]@{ Passed = $true; FailureCount = 0; RawErrors = '' } } `
            -Mock

        $loop.Passed | Should -BeTrue
        $loop.Attempts | Should -Be 1
        $loop.FinalVerdict | Should -Be 'APPROVE'
        $loop.Checkpoints.Count | Should -Be 1
        $loop.Checkpoints[0].Created | Should -BeTrue
    }

    It 'triggers a retry loop when critic responds with VERDICT: REQUEST_CHANGES' {
        $repoPath = New-VerifyTempRepo -Path (Join-Path -Path $TestDrive -ChildPath 'retry-repo')
        $script:CriticCall = 0
        $script:RetryFeedback = ''

        $criticRunner = {
            param($profileName, $command, $cliArgs, $prompt, $sandboxApplied)
            $script:CriticCall += 1
            if ($script:CriticCall -eq 1) {
                return [PSCustomObject]@{ ExitCode = 0; Output = "VERDICT: REQUEST_CHANGES`n- Missing null guard in app.ps1."; Error = '' }
            }
            return [PSCustomObject]@{ ExitCode = 0; Output = "VERDICT: APPROVE`n- Null guard added."; Error = '' }
        }

        $onRetry = {
            param($attempt, $stage, $feedback)
            $script:RetryFeedback = "$stage`: $feedback"
        }

        $loop = Invoke-VerifyAndCriticLoop `
            -WorktreePath $repoPath `
            -Config $script:Config `
            -SpecText '## Goal`nAdd null guard.' `
            -RequestedMode 'gated' `
            -ChangedFiles @('app.ps1') `
            -MaxRetries 3 `
            -CheckRunner { param($wt, $f) return [PSCustomObject]@{ Passed = $true; FailureCount = 0; RawErrors = '' } } `
            -CriticRunner $criticRunner `
            -OnRetry $onRetry `
            -SkipCheckpoint

        $loop.Passed | Should -BeTrue
        $loop.Attempts | Should -Be 2
        $loop.FinalVerdict | Should -Be 'APPROVE'
        $script:RetryFeedback | Should -Match 'CRITIC:'
        $script:RetryFeedback | Should -Match 'Missing null guard'
    }

    It 'fails closed to REQUEST_CHANGES when critic omits explicit APPROVE verdict' {
        $ambiguousRunner = {
            param($profileName, $command, $cliArgs, $prompt, $sandboxApplied)
            return [PSCustomObject]@{ ExitCode = 0; Output = 'Looks mostly fine I guess.'; Error = '' }
        }
        $review = Invoke-CriticReview `
            -Config $script:Config `
            -SpecText 'Spec' `
            -CompactDiff '+line' `
            -CliRunner $ambiguousRunner

        $review.Approved | Should -BeFalse
        $review.Verdict | Should -Be 'REQUEST_CHANGES'
    }
}
