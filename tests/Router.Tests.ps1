BeforeAll {
    $projectRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $projectRoot -ChildPath 'src\JarvisOps.psd1'
    Import-Module -Name $manifestPath -Force
    $script:Config = [PSCustomObject]@{
        general = [PSCustomObject]@{
            default_mode              = 'gated'
            max_retries_per_milestone = 3
            max_parallel_tasks        = 3
            worktree_root             = '../.worktrees'
        }
        agents = [PSCustomObject]@{
            profiles = [PSCustomObject]@{
                agy = [PSCustomObject]@{
                    command         = 'agy'
                    sandbox_capable = $true
                    tier            = 'primary'
                }
                opencode = [PSCustomObject]@{
                    command         = 'opencode'
                    sandbox_capable = $false
                    tier            = 'secondary'
                }
                ollama_local = [PSCustomObject]@{
                    command         = 'ollama'
                    model           = 'qwen2.5-coder:7b'
                    sandbox_capable = $true
                    tier            = 'fallback'
                }
            }
            roles = [PSCustomObject]@{
                spec    = @('agy', 'opencode', 'ollama_local')
                planner = @('agy', 'opencode', 'ollama_local')
                builder = @('agy', 'opencode', 'ollama_local')
                critic  = @('opencode', 'ollama_local', 'agy')
            }
        }
    }
}

Describe 'Phase 5 Role Resolution & Prompt Templates' {
    It 'resolves role aliases to canonical orchestrator roles' -TestCases @(
        @{ InputRole = 'spec'; Expected = 'spec' }
        @{ InputRole = 'triage'; Expected = 'triage' }
        @{ InputRole = 'plan'; Expected = 'planner' }
        @{ InputRole = 'planner'; Expected = 'planner' }
        @{ InputRole = 'build'; Expected = 'builder' }
        @{ InputRole = 'builder'; Expected = 'builder' }
        @{ InputRole = 'review'; Expected = 'critic' }
        @{ InputRole = 'critic'; Expected = 'critic' }
    ) {
        param($InputRole, $Expected)
        Resolve-OrchRoleName -Role $InputRole | Should -Be $Expected
    }

    It 'loads prompt templates for all roles and keeps critic strictly diff-only' {
        Get-AgentPromptTemplate -Role 'spec' | Should -Match 'Acceptance Criteria'
        Get-AgentPromptTemplate -Role 'plan' | Should -Match 'Verification:'
        Get-AgentPromptTemplate -Role 'build' | Should -Match 'AGENTS\.md'
        $critic = Get-AgentPromptTemplate -Role 'review'
        $critic | Should -Match 'git diff'
        $critic | Should -Match 'SPEC\.md'
        $critic | Should -Match 'VERDICT: APPROVE'
    }
}

Describe 'Phase 5 Rate-Limit Detection & Sandbox Enforcement (CliAdapter.ps1)' {
    It 'detects HTTP 429, rate-limit, quota, and timeout errors' -TestCases @(
        @{ Text = 'HTTP 429 Too Many Requests' }
        @{ Text = 'Error: rate limit exceeded for free tier' }
        @{ Text = 'quota exceeded for today' }
        @{ Text = 'Request timed out after 120s' }
    ) {
        param($Text)
        Test-AgentRateLimitError -Text $Text | Should -BeTrue
    }

    It 'returns false for normal errors without rate-limit markers' {
        Test-AgentRateLimitError -Text 'SyntaxError: unexpected token' | Should -BeFalse
    }

    It 'blocks unsandboxed agent profile in auto mode' {
        $unsandboxed = $script:Config.agents.profiles.opencode
        $res = Invoke-AgentCli -AgentProfile $unsandboxed -ProfileName 'opencode' -Prompt 'hi' -Mode 'auto' -Mock
        $res.Success | Should -BeFalse
        $res.ExitCode | Should -Be 126
        $res.Error | Should -Match 'sandbox_capable'
    }

    It 'injects sandbox flag for sandbox_capable agent in auto mode' {
        $capturedArgs = @()
        $runner = {
            param($profileName, $command, $cliArgs, $prompt, $sandboxApplied)
            $script:CapturedArgs = @($cliArgs)
            return [PSCustomObject]@{ ExitCode = 0; Output = 'ok'; Error = '' }
        }
        $sandboxed = $script:Config.agents.profiles.agy
        $res = Invoke-AgentCli -AgentProfile $sandboxed -ProfileName 'agy' -Prompt 'hi' -Mode 'auto' -CliRunner $runner
        $res.Success | Should -BeTrue
        $res.SandboxApplied | Should -BeTrue
        $script:CapturedArgs | Should -Contain '--sandbox'
    }
}

Describe 'Phase 5 Free-Tier Failover Router (Router.ps1)' {
    It 'fails over automatically on HTTP 429 to the next configured provider' {
        $runner = {
            param($profileName, $command, $cliArgs, $prompt, $sandboxApplied)
            if ($profileName -eq 'agy') {
                return [PSCustomObject]@{ ExitCode = 429; Output = ''; Error = 'HTTP 429 rate limit exceeded' }
            }
            return [PSCustomObject]@{ ExitCode = 0; Output = "Handled by $profileName"; Error = '' }
        }

        $res = Invoke-AgentRole -Config $script:Config -Role 'builder' -Prompt 'Build M1' -Mode 'gated' -CliRunner $runner
        $res.Success | Should -BeTrue
        $res.SelectedProfile | Should -Be 'opencode'
        $res.UsedFallback | Should -BeTrue
        $res.FailoverCount | Should -Be 1
        $res.Attempts.Count | Should -Be 2
        $res.Attempts[0].IsRateLimited | Should -BeTrue
        $res.Output | Should -Be 'Handled by opencode'
    }

    It 'skips unsandboxed fallback in auto mode and fails over to sandboxed ollama_local' {
        $runner = {
            param($profileName, $command, $cliArgs, $prompt, $sandboxApplied)
            if ($profileName -eq 'agy') {
                return [PSCustomObject]@{ ExitCode = 1; Output = ''; Error = 'quota exceeded' }
            }
            return [PSCustomObject]@{ ExitCode = 0; Output = "Sandboxed fallback: $profileName"; Error = '' }
        }

        $res = Invoke-AgentRole -Config $script:Config -Role 'plan' -Prompt 'Plan task' -Mode 'auto' -CliRunner $runner
        $res.Success | Should -BeTrue
        $res.SelectedProfile | Should -Be 'ollama_local'
        $res.FailoverCount | Should -Be 2
        $res.Attempts.Count | Should -Be 3
        $res.Attempts[1].ProfileName | Should -Be 'opencode'
        $res.Attempts[1].Success | Should -BeFalse
    }

    It 'returns Success = false with all attempt records when every provider fails' {
        $runner = {
            param($profileName, $command, $cliArgs, $prompt, $sandboxApplied)
            return [PSCustomObject]@{ ExitCode = 429; Output = ''; Error = '429 Too Many Requests' }
        }

        $res = Invoke-AgentRole -Config $script:Config -Role 'spec' -Prompt 'Draft spec' -Mode 'gated' -CliRunner $runner
        $res.Success | Should -BeFalse
        $res.SelectedProfile | Should -Be ''
        $res.Attempts.Count | Should -Be 3
        $res.FailoverCount | Should -Be 2
    }

    It 'runs zero-token mock adapter across all core roles' {
        foreach ($role in @('spec', 'planner', 'builder', 'critic')) {
            $res = Invoke-AgentRole -Config $script:Config -Role $role -Prompt 'test' -Mode 'gated' -Mock
            $res.Success | Should -BeTrue
            $res.Result.UsedMock | Should -BeTrue
            $res.Output | Should -Not -BeNullOrEmpty
        }
        $criticRes = Invoke-AgentRole -Config $script:Config -Role 'review' -Prompt 'diff' -Mode 'gated' -Mock
        $criticRes.Output | Should -Match 'VERDICT: APPROVE'
    }
}
