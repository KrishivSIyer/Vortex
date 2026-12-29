#Requires -Version 5.1
<#
.SYNOPSIS
    Single-command CLI entry point for JARVIS-Ops V2 (PowerShell).
.DESCRIPTION
    Supports subcommands: run, verify, status, clean, and help.
.EXAMPLE
    .\orch.ps1 status
.EXAMPLE
    .\orch.ps1 run 12,15 --mode gated --mock
.EXAMPLE
    .\orch.ps1 verify
.EXAMPLE
    .\orch.ps1 clean
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = 'help',

    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$RemainingArgs = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$moduleManifest = Join-Path -Path $PSScriptRoot -ChildPath 'src\JarvisOps.psd1'
Import-Module -Name $moduleManifest -Force

$script:Version = '0.2.0'

function Show-OrchUsage {
    @"
JARVIS-Ops V2 (v$script:Version) - 100% PowerShell AI Coding Orchestrator

Usage:
  .\orch.ps1 task <id> [--mode guided|gated|auto] [--mock] [--config <path>]
  .\orch.ps1 run <ids> [--mode guided|gated|auto] [--mock] [--config <path>]
  .\orch.ps1 verify [--config <path>]
  .\orch.ps1 status [--config <path>]
  .\orch.ps1 clean [--config <path>]
  .\orch.ps1 help

Commands:
  task     Run the full 9-stage pipeline for a single task/issue ID
  run      Run one or more task/issue IDs in parallel isolated worktrees
  verify   Run change-aware verification checks on the current repository
  status   Show orchestrator version and active orchestrator.json summary
  clean    Remove .runs/ and temporary artifacts
  help     Display this help message
"@
}

function ConvertFrom-OrchArg {
    param(
        [string[]]$InputArgs
    )

    $opts = [ordered]@{
        Ids    = [System.Collections.Generic.List[string]]::new()
        Mode   = $null
        Mock   = $false
        Config = $null
    }

    $index = 0
    while ($index -lt $InputArgs.Count) {
        $token = $InputArgs[$index]
        switch -Regex ($token) {
            '^(-{1,2}mode|-m)$' {
                if (($index + 1) -ge $InputArgs.Count) {
                    throw "Missing value for option '$token'. Expected: guided, gated, or auto."
                }
                $opts.Mode = $InputArgs[$index + 1].ToLowerInvariant()
                $index += 2
            }
            '^(-{1,2}mock)$' {
                $opts.Mock = $true
                $index += 1
            }
            '^(-{1,2}config|-c)$' {
                if (($index + 1) -ge $InputArgs.Count) {
                    throw "Missing value for option '$token'."
                }
                $opts.Config = $InputArgs[$index + 1]
                $index += 2
            }
            '^(-{1,2}help|-h)$' {
                $opts.Help = $true
                $index += 1
            }
            default {
                foreach ($part in ($token -split '[,\s]+')) {
                    $trimmed = $part.Trim()
                    if (-not [string]::IsNullOrWhiteSpace($trimmed)) {
                        $opts.Ids.Add($trimmed)
                    }
                }
                $index += 1
            }
        }
    }

    return [PSCustomObject]$opts
}

function Invoke-OrchCommand {
    param(
        [string]$Action,
        [string[]]$ExtraArgs
    )

    $normalized = $Action.ToLowerInvariant()
    if ($normalized -in @('help', '-h', '--help', '-help')) {
        Show-OrchUsage
        return
    }

    $options = ConvertFrom-OrchArg -InputArgs $ExtraArgs
    if ($options.PSObject.Properties.Name -contains 'Help' -and $options.Help) {
        Show-OrchUsage
        return
    }

    $cfg = if ($options.Config) { Get-OrchConfig -Path $options.Config } else { Get-OrchConfig }

    switch ($normalized) {
        'status' {
            $profiles = @($cfg.agents.profiles.PSObject.Properties.Name) -join ', '
            @(
                "JARVIS-Ops V2 v$script:Version"
                "PowerShell    : $($PSVersionTable.PSVersion)"
                "Config source : $($cfg._Source)"
                "Default mode  : $($cfg.general.default_mode)"
                "Max retries   : $($cfg.general.max_retries_per_milestone)"
                "Max parallel  : $($cfg.general.max_parallel_tasks)"
                "Worktree root : $($cfg.general.worktree_root)"
                "Agent profiles: $profiles"
                "Token budgets : spec=$($cfg.token_slasher.max_spec_tokens), plan=$($cfg.token_slasher.max_plan_tokens), build=$($cfg.token_slasher.max_build_tokens)"
                "TTS           : enabled=$($cfg.tts.enabled), backend=$($cfg.tts.backend), sapi_fallback=$($cfg.tts.fallback_to_windows_sapi)"
            )
        }
        'task' {
            if ($options.Ids.Count -eq 0) {
                throw "No task ID provided. Example: .\orch.ps1 task 12 --mode gated --mock"
            }
            $effectiveMode = if ($options.Mode) { $options.Mode } else { $cfg.general.default_mode }
            if ($effectiveMode -notin @('guided', 'gated', 'auto')) {
                throw "Invalid mode '$effectiveMode'. Must be one of: guided, gated, auto."
            }
            $res = Invoke-OrchTaskPipeline `
                -TaskId $options.Ids[0] `
                -RequestedMode $effectiveMode `
                -Config $cfg `
                -RepoRoot $PSScriptRoot `
                -Mock:$options.Mock `
                -Force
            "[JARVIS-Ops V2 v$script:Version] Task $($res.TaskId) finished: Status=$($res.Status), Mode=$($res.Mode), TokensSaved=$($res.TokensSavedPct)%, PR=$($res.PrUrl)"
        }
        'run' {
            if ($options.Ids.Count -eq 0) {
                throw "No task IDs provided. Example: .\orch.ps1 run 12,15 --mode gated"
            }
            $effectiveMode = if ($options.Mode) { $options.Mode } else { $cfg.general.default_mode }
            if ($effectiveMode -notin @('guided', 'gated', 'auto')) {
                throw "Invalid mode '$effectiveMode'. Must be one of: guided, gated, auto."
            }
            $mockLabel = if ($options.Mock) { ' (mock)' } else { '' }
            $idList = $options.Ids -join ', '
            "[JARVIS-Ops V2 v$script:Version] Dispatching task(s) [$idList] in '$effectiveMode' mode$mockLabel..."
            $herdResults = @(Start-OrchHerd `
                    -TaskIds $options.Ids.ToArray() `
                    -Mode $effectiveMode `
                    -Config $cfg `
                    -RepoRoot $PSScriptRoot `
                    -Mock:$options.Mock `
                    -Force)
            $table = $herdResults | Select-Object TaskId, Mode, Phase, Milestone, TokensSavedPct, Status, PrUrl | Format-Table -AutoSize | Out-String
            $table.TrimEnd()
        }
        'verify' {
            $verifyRes = Invoke-OrchVerifyGate -WorktreePath $PSScriptRoot -Config $cfg -RequestedMode $cfg.general.default_mode
            $checksLabel = if ($verifyRes.ChecksRun.Count -gt 0) { $verifyRes.ChecksRun -join ', ' } else { 'none' }
            $skippedLabel = if ($verifyRes.ChecksSkipped.Count -gt 0) { $verifyRes.ChecksSkipped -join '; ' } else { 'none' }
            $statusLabel = if ($verifyRes.Passed) { 'PASSED' } else { "FAILED ($($verifyRes.FailureCount) issue(s))" }
            @(
                "[JARVIS-Ops V2 v$script:Version] Verify gate: $statusLabel"
                "Checks run     : $checksLabel"
                "Checks skipped : $skippedLabel"
                "Safety mode    : $($verifyRes.SafetyDecision.EffectiveMode) (downgraded=$($verifyRes.SafetyDecision.Downgraded))"
            )
            if (-not $verifyRes.Passed -and -not [string]::IsNullOrWhiteSpace($verifyRes.SlashedErrors)) {
                $verifyRes.SlashedErrors
            }
        }
        'clean' {
            $runsPath = Join-Path -Path $PSScriptRoot -ChildPath '.runs'
            if (Test-Path -Path $runsPath) {
                Write-Output "[JARVIS-Ops V2 v$script:Version] Found .runs/ at $runsPath (cleanup automation will be completed in Phase 2)."
            }
            else {
                Write-Output "[JARVIS-Ops V2 v$script:Version] Nothing to clean (.runs/ does not exist)."
            }
        }
        default {
            throw "Unknown command '$Action'. Run '.\orch.ps1 help' for usage."
        }
    }
}

Invoke-OrchCommand -Action $Command -ExtraArgs $RemainingArgs
