#Requires -Version 5.1
<#
.SYNOPSIS
    Root module loader for JarvisOps.
.DESCRIPTION
    Dot-sources all .ps1 files under src/ subdirectories in deterministic order.
#>

Set-StrictMode -Version Latest

$moduleRoot = $PSScriptRoot
$subDirs = @('Core', 'Safety', 'Slasher', 'Agents', 'Verify', 'TTS', 'Integrations')

foreach ($dir in $subDirs) {
    $fullDir = Join-Path -Path $moduleRoot -ChildPath $dir
    if (-not (Test-Path -Path $fullDir -PathType Container)) {
        continue
    }

    $scripts = Get-ChildItem -Path $fullDir -Filter '*.ps1' -File | Sort-Object -Property Name
    foreach ($script in $scripts) {
        . $script.FullName
    }
}

$publicFunctions = @(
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
) | Where-Object { Get-Command -Name $_ -ErrorAction SilentlyContinue }

if ($publicFunctions) {
    Export-ModuleMember -Function $publicFunctions
}
