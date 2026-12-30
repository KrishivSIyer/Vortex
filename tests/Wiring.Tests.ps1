BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module (Join-Path -Path $repoRoot -ChildPath 'src\JarvisOps.psd1') -Force
    $script:ConfigPath = Join-Path -Path $repoRoot -ChildPath 'orchestrator.json'
    $script:HerdrTemplate = Join-Path -Path $repoRoot -ChildPath 'config\herdr.config.toml'
    $script:Config = Get-OrchConfig -Path $script:ConfigPath
}

Describe 'Vortex Multi-Agent Wiring' {
    Context 'orchestrator.json configuration' {
        It 'loads without errors via Get-OrchConfig' {
            $script:Config | Should -Not -BeNullOrEmpty
            $script:Config.general.default_mode | Should -Be 'gated'
        }

        It 'defines agy_cli, opencode_cli, and ollama_local profiles with no API key required for Ollama' {
            $profiles = $script:Config.agents.profiles
            $profiles.agy_cli | Should -Not -BeNullOrEmpty
            $profiles.agy_cli.command | Should -Be 'agy'
            $profiles.agy_cli.sandbox_capable | Should -BeTrue
            $profiles.agy_cli.timeout_sec | Should -Be 300

            $profiles.opencode_cli | Should -Not -BeNullOrEmpty
            $profiles.opencode_cli.command | Should -Be 'opencode'
            $profiles.opencode_cli.args | Should -Contain 'run'
            $profiles.opencode_cli.args | Should -Contain '--auto'
            $profiles.opencode_cli.args | Should -Not -Contain '--archived'
            $profiles.opencode_cli.sandbox_capable | Should -BeTrue
            $profiles.opencode_cli.timeout_sec | Should -Be 300

            $profiles.ollama_local | Should -Not -BeNullOrEmpty
            $profiles.ollama_local.endpoint | Should -Be 'http://localhost:11434/v1/chat/completions'
            $profiles.ollama_local.model | Should -Be 'qwen3.5-4b-64k'
            $profiles.ollama_local.sandbox_capable | Should -BeTrue
            $profiles.ollama_local.timeout_sec | Should -Be 180
            ($profiles.ollama_local.PSObject.Properties.Name -contains 'api_key_env') | Should -BeFalse
        }

        It 'routes triage to ollama_local and builder to opencode_cli -> agy_cli escalation' {
            $triage = @(Get-OrchRoleCandidate -Config $script:Config -Role 'triage')
            $spec = @(Get-OrchRoleCandidate -Config $script:Config -Role 'spec')
            $planner = @(Get-OrchRoleCandidate -Config $script:Config -Role 'planner')
            $builder = @(Get-OrchRoleCandidate -Config $script:Config -Role 'builder')
            $critic = @(Get-OrchRoleCandidate -Config $script:Config -Role 'critic')

            $triage[0].ProfileName | Should -Be 'ollama_local'
            $spec[0].ProfileName | Should -Be 'agy_cli'
            $spec[1].ProfileName | Should -Be 'ollama_local'
            $planner[0].ProfileName | Should -Be 'agy_cli'
            $builder[0].ProfileName | Should -Be 'opencode_cli'
            $builder[1].ProfileName | Should -Be 'agy_cli'
            $critic[0].ProfileName | Should -Be 'agy_cli'
        }

        It 'keeps the Ultron TTS preset and ffmpeg_exe enabled' {
            $script:Config.tts.voice_preset | Should -Be 'ultron'
            $script:Config.tts.ffmpeg_exe | Should -Be 'ffmpeg'
        }
    }

    Context 'Builder timeout escalation (opencode_cli -> agy_cli)' {
        It 'automatically escalates to agy_cli when opencode_cli times out' {
            $capturedOpenCodeArgs = @()
            $runner = {
                param($profileName, $command, $cliArgs, $prompt, $sandboxApplied)
                if ($profileName -eq 'opencode_cli') {
                    $script:CapturedOpenCodeArgs = @($cliArgs)
                    return [PSCustomObject]@{
                        ExitCode = 124
                        Output   = ''
                        Error    = 'Process timed out after 300s'
                    }
                }
                return [PSCustomObject]@{
                    ExitCode = 0
                    Output   = 'Escalated build succeeded'
                    Error    = ''
                }
            }

            $res = Invoke-AgentRole -Config $script:Config -Role 'builder' -Prompt 'Implement feature' -Mode 'gated' -CliRunner $runner
            $res.Success | Should -BeTrue
            $res.SelectedProfile | Should -Be 'agy_cli'
            $res.UsedFallback | Should -BeTrue
            $res.FailoverCount | Should -Be 1
            $res.Attempts[0].ProfileName | Should -Be 'opencode_cli'
            $res.Attempts[0].IsTimeout | Should -BeTrue
            $script:CapturedOpenCodeArgs | Should -Contain 'run'
            $script:CapturedOpenCodeArgs | Should -Contain '--auto'
            $script:CapturedOpenCodeArgs | Should -Not -Contain '--archived'
        }
    }

    Context 'Herdr Windows config template' {
        It 'exists and configures kitty_graphics = false and worktrees directory' {
            Test-Path -Path $script:HerdrTemplate | Should -BeTrue
            $content = Get-Content -Path $script:HerdrTemplate -Raw
            $content | Should -Match 'kitty_graphics\s*=\s*false'
            $content | Should -Match '\.worktrees'
        }
    }
}
