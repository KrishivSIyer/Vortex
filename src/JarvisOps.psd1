@{
    RootModule        = 'JarvisOps.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = '7f4e9a2c-3d6b-4e81-9c1a-2b5f8d4e6a10'
    Author            = 'JARVIS-Ops'
    CompanyName       = 'JARVIS-Ops'
    Copyright         = '(c) 2026 JARVIS-Ops. Open-Source.'
    Description       = 'Free, token-efficient 100% PowerShell AI coding orchestrator with fail-closed safety and async TTS.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-OrchConfig'
        'Test-OrchConfig'
        'Initialize-RunState'
        'Get-RunState'
        'Update-RunState'
        'Initialize-OrchTargetRepo'
        'New-OrchWorktree'
        'Remove-OrchWorktree'
        'New-OrchCheckpoint'
        'Invoke-OrchRollback'
        'Get-OrchChangedFiles'
        'Get-OrchCompactDiff'
        'Test-OrchSafety'
        'Get-OrchRepoMap'
        'Invoke-OrchLogTrim'
        'Get-OrchTokenEstimate'
        'New-OrchCompressionReport'
        'Invoke-OrchBudgetEnforce'
        'Test-AgentRateLimitError'
        'Get-AgentPromptTemplate'
        'Invoke-OpenAIAgentEndpoint'
        'Invoke-AgentCli'
        'Resolve-OrchRoleName'
        'Get-OrchRoleCandidate'
        'Invoke-AgentRole'
        'Invoke-OrchVerifyGate'
        'Invoke-CriticReview'
        'Invoke-VerifyAndCriticLoop'
        'Format-JarvisMessage'
        'Test-JarvisQuietHour'
        'Get-JarvisFfmpegArg'
        'Get-JarvisTtsBackend'
        'Send-JarvisAlert'
        'Get-OrchGitHubIssue'
        'Publish-OrchPullRequest'
        'Invoke-OrchTaskPipeline'
        'Start-OrchHerd'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags = @('Orchestrator', 'AI', 'PowerShell', 'JarvisOps')
        }
    }
}
