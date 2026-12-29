#Requires -Version 5.1
<#
.SYNOPSIS
    Aggregates .runs/task-*/metrics.json into a Markdown JARVIS-Ops benchmark scorecard.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$RunsRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($RunsRoot)) {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $RunsRoot = Join-Path -Path $repoRoot -ChildPath '.runs'
}

if (-not (Test-Path -Path $RunsRoot -PathType Container)) {
    @"
# JARVIS-Ops Benchmark Scorecard

- **Total Stack Cost:** `$0.00`
- **Runs Analyzed:** `0`

_No `.runs/task-*/metrics.json` files found yet. Run `.\orch.ps1 run 101,102 --mode gated --mock` first._
"@
    return
}

$metricFiles = @(Get-ChildItem -Path $RunsRoot -Filter 'metrics.json' -Recurse -File | Sort-Object -Property FullName)
if ($metricFiles.Count -eq 0) {
    @"
# JARVIS-Ops Benchmark Scorecard

- **Total Stack Cost:** `$0.00`
- **Runs Analyzed:** `0`

_No metrics files found under `$RunsRoot`._
"@
    return
}

$rows = [System.Collections.Generic.List[object]]::new()
$totalRaw = 0
$totalSlashed = 0
$firstPassCount = 0
$totalFailovers = 0
$totalRollbacks = 0
$totalDowngrades = 0
$totalCost = 0.0

foreach ($file in $metricFiles) {
    $data = Get-Content -Path $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $rows.Add($data)
    $totalRaw += [int]$data.raw_tokens
    $totalSlashed += [int]$data.slashed_tokens
    if ($data.first_pass_verify -eq $true) {
        $firstPassCount += 1
    }
    $totalFailovers += [int]$data.failovers
    $totalRollbacks += [int]$data.rollbacks
    $totalDowngrades += [int]$data.safety_downgrades
    $totalCost += [double]$data.total_cost_usd
}

$runCount = $rows.Count
$avgSaved = if ($totalRaw -gt 0) {
    [math]::Round((($totalRaw - $totalSlashed) / $totalRaw) * 100.0, 1)
}
else {
    0.0
}
$firstPassRate = [math]::Round(($firstPassCount / $runCount) * 100.0, 1)

$lines = [System.Collections.Generic.List[string]]::new()
$lines.Add('# JARVIS-Ops Benchmark Scorecard')
$lines.Add('')
$lines.Add('| Metric | Value |')
$lines.Add('| :--- | ---: |')
$lines.Add("| Total Stack Cost | `$$([string]::Format('{0:0.00}', $totalCost)) |")
$lines.Add("| Runs Analyzed | $runCount |")
$lines.Add("| Total Raw Tokens | $totalRaw |")
$lines.Add("| Total Slashed Tokens | $totalSlashed |")
$lines.Add("| Average Token Savings | $avgSaved% |")
$lines.Add("| First-Pass Verification Rate | $firstPassRate% |")
$lines.Add("| Failovers Handled | $totalFailovers |")
$lines.Add("| Rollbacks Triggered | $totalRollbacks |")
$lines.Add("| Safety Downgrades | $totalDowngrades |")
$lines.Add('')
$lines.Add('## Per-Task Breakdown')
$lines.Add('')
$lines.Add('| Task | Mode | Status | Raw Tokens | Slashed | Saved % | 1st-Pass | Failovers | Rollbacks | Downgrades |')
$lines.Add('| :--- | :--- | :--- | ---: | ---: | ---: | :---: | ---: | ---: | ---: |')

foreach ($row in $rows) {
    $fp = if ($row.first_pass_verify -eq $true) { 'Yes' } else { 'No' }
    $lines.Add("| $($row.task_id) | $($row.effective_mode) | $($row.status) | $($row.raw_tokens) | $($row.slashed_tokens) | $($row.percent_saved)% | $fp | $($row.failovers) | $($row.rollbacks) | $($row.safety_downgrades) |")
}

$lines -join "`n"
