BeforeAll {
    $projectRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $projectRoot -ChildPath 'src\JarvisOps.psd1'
    Import-Module -Name $manifestPath -Force

    $script:SandboxedAgent = [PSCustomObject]@{
        command         = 'agy'
        sandbox_capable = $true
        tier            = 'primary'
    }

    $script:UnsandboxedAgent = [PSCustomObject]@{
        command         = 'opencode'
        sandbox_capable = $false
        tier            = 'secondary'
    }
}

Describe 'Phase 3 Safety & Trust Gate (SafetyGate.ps1)' {
    It 'allows auto mode for a safe task with a sandboxed agent' {
        $decision = Test-OrchSafety `
            -RequestedMode 'auto' `
            -AgentProfile $script:SandboxedAgent `
            -IssueText 'Add a helper function to format console timestamps cleanly.' `
            -ChangedFiles @('src/Core/Format.ps1', 'tests/Format.Tests.ps1')

        $decision.RequestedMode | Should -Be 'auto'
        $decision.EffectiveMode | Should -Be 'auto'
        $decision.Downgraded | Should -BeFalse
        $decision.FailClosed | Should -BeFalse
        $decision.SensitiveMatches.Count | Should -Be 0
    }

    It 'downgrades auto to gated when agent CLI is not sandbox_capable' {
        $decision = Test-OrchSafety `
            -RequestedMode 'auto' `
            -AgentProfile $script:UnsandboxedAgent `
            -IssueText 'Improve README formatting.' `
            -ChangedFiles @('README.md')

        $decision.EffectiveMode | Should -Be 'gated'
        $decision.Downgraded | Should -BeTrue
        $decision.AgentSandboxCapable | Should -BeFalse
        ($decision.Reasons -join ' ') | Should -Match 'sandbox_capable'
    }

    It 'downgrades auto to gated on sensitive issue keywords across all 5 categories' -TestCases @(
        @{ Text = 'Refactor OAuth token refresh flow'; Category = 'Auth/Crypto' }
        @{ Text = 'Load API credential from .env file'; Category = 'Secrets/Env' }
        @{ Text = 'Add Prisma schema migration step'; Category = 'Data/Migrations' }
        @{ Text = 'Bump dependencies in package.json'; Category = 'Dependencies' }
        @{ Text = 'Update .github/workflows/ci.yml runner'; Category = 'CI/CD & Config' }
    ) {
        param($Text, $Category)
        $decision = Test-OrchSafety `
            -RequestedMode 'auto' `
            -AgentProfile $script:SandboxedAgent `
            -IssueText $Text `
            -ChangedFiles @('docs/notes.md')

        $decision.EffectiveMode | Should -Be 'gated'
        $decision.Downgraded | Should -BeTrue
        ($decision.SensitiveMatches -join ' ') | Should -Match ([regex]::Escape($Category))
    }

    It 'downgrades auto to gated on sensitive changed file paths across all 5 categories' -TestCases @(
        @{ Path = 'src/auth/jwt.ps1'; Category = 'Auth/Crypto' }
        @{ Path = 'config/.env.production'; Category = 'Secrets/Env' }
        @{ Path = 'db/migrations/001_init.sql'; Category = 'Data/Migrations' }
        @{ Path = 'src/JarvisOps.psd1'; Category = 'Dependencies' }
        @{ Path = 'orchestrator.json'; Category = 'CI/CD & Config' }
        @{ Path = 'src/Safety/SafetyGate.ps1'; Category = 'CI/CD & Config' }
        @{ Path = '.github/workflows/test.yml'; Category = 'CI/CD & Config' }
    ) {
        param($Path, $Category)
        $decision = Test-OrchSafety `
            -RequestedMode 'auto' `
            -AgentProfile $script:SandboxedAgent `
            -IssueText 'Minor cleanup task.' `
            -ChangedFiles @($Path)

        $decision.EffectiveMode | Should -Be 'gated'
        $decision.Downgraded | Should -BeTrue
        ($decision.SensitiveMatches -join ' ') | Should -Match ([regex]::Escape($Category))
    }

    It 'fails closed to gated when issue text is empty or null' {
        $decision = Test-OrchSafety `
            -RequestedMode 'auto' `
            -AgentProfile $script:SandboxedAgent `
            -IssueText '' `
            -ChangedFiles @('README.md')

        $decision.EffectiveMode | Should -Be 'gated'
        $decision.Downgraded | Should -BeTrue
        $decision.FailClosed | Should -BeTrue
    }

    It 'fails closed to gated when agent profile is null or malformed' {
        $nullAgent = Test-OrchSafety -RequestedMode 'auto' -AgentProfile $null -IssueText 'Safe text.' -ChangedFiles @()
        $nullAgent.EffectiveMode | Should -Be 'gated'
        $nullAgent.FailClosed | Should -BeTrue

        $badAgent = [PSCustomObject]@{ command = 'mystery'; sandbox_capable = 'yes' }
        $badDecision = Test-OrchSafety -RequestedMode 'auto' -AgentProfile $badAgent -IssueText 'Safe text.' -ChangedFiles @()
        $badDecision.EffectiveMode | Should -Be 'gated'
        $badDecision.FailClosed | Should -BeTrue
    }

    It 'fails closed to gated when requested mode is invalid' {
        $decision = Test-OrchSafety `
            -RequestedMode 'turbo' `
            -AgentProfile $script:SandboxedAgent `
            -IssueText 'Safe text.' `
            -ChangedFiles @()

        $decision.EffectiveMode | Should -Be 'gated'
        $decision.Downgraded | Should -BeTrue
        $decision.FailClosed | Should -BeTrue
    }

    It 'preserves guided mode while still reporting sensitive matches' {
        $decision = Test-OrchSafety `
            -RequestedMode 'guided' `
            -AgentProfile $script:UnsandboxedAgent `
            -IssueText 'Rotate secret keys in vault' `
            -ChangedFiles @('Dockerfile')

        $decision.EffectiveMode | Should -Be 'guided'
        $decision.Downgraded | Should -BeFalse
        $decision.SensitiveMatches.Count | Should -BeGreaterThan 0
    }
}
