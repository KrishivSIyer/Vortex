BeforeAll {
    $projectRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $projectRoot -ChildPath 'src\JarvisOps.psd1'
    Import-Module -Name $manifestPath -Force
    $script:OrchPath = Join-Path -Path $projectRoot -ChildPath 'orch.ps1'
}

Describe 'Phase 1 Config (Get-OrchConfig & Test-OrchConfig)' {
    It 'loads default orchestrator.json from the repo root' {
        $cfg = Get-OrchConfig -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'orchestrator.json')
        $cfg.general.default_mode | Should -Be 'gated'
        $cfg.agents.profiles.agy.sandbox_capable | Should -BeTrue
        $cfg.agents.profiles.opencode.sandbox_capable | Should -BeFalse
        $cfg.tts.backend | Should -Be 'piper'
    }

    It 'throws FileNotFoundException for an explicit missing config path' {
        { Get-OrchConfig -Path (Join-Path -Path $TestDrive -ChildPath 'does-not-exist.json') } | Should -Throw
    }

    It 'rejects invalid default_mode in Test-OrchConfig' {
        $cfg = Get-OrchConfig -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'orchestrator.json')
        $cfg.general.default_mode = 'yolo'
        $result = Test-OrchConfig -Config $cfg
        $result.IsValid | Should -BeFalse
        $result.Errors | Should -Not -BeNullOrEmpty
    }

    It 'merges safe defaults when optional sections are omitted' {
        $partialPath = Join-Path -Path $TestDrive -ChildPath 'partial.json'
        '{"general":{"default_mode":"auto"}}' | Set-Content -Path $partialPath -Encoding UTF8
        $cfg = Get-OrchConfig -Path $partialPath
        $cfg.general.default_mode | Should -Be 'auto'
        $cfg.general.max_retries_per_milestone | Should -Be 3
        $cfg.token_slasher.max_build_tokens | Should -Be 16000
    }
}

Describe 'Phase 1 CLI (orch.ps1)' {
    It 'prints help usage' {
        $output = (& $script:OrchPath help) -join "`n"
        $output | Should -Match 'JARVIS-Ops V2'
        $output | Should -Match 'Usage:'
    }

    It 'prints active config status' {
        $output = (& $script:OrchPath status) -join "`n"
        $output | Should -Match 'JARVIS-Ops V2'
        $output | Should -Match 'Default mode\s*:\s*gated'
    }

    It 'queues multiple task IDs in run stub with --mode and --mock' {
        $output = (& $script:OrchPath run '12,15' '--mode' 'gated' '--mock') -join "`n"
        $output | Should -Match '12, 15'
        $output | Should -Match "gated"
        $output | Should -Match 'mock'
    }
}
