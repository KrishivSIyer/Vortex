#Requires -Version 5.1
<#
.SYNOPSIS
    Lightweight preflight / doctor check for the Vortex multi-agent stack.
.DESCRIPTION
    Checks orchestrator.json validity, local Ollama reachability + model availability,
    required CLI binaries on PATH (agy, opencode, herdr, gh, git), and optionally runs
    a live triage prompt against local Ollama with -LiveOllama.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [switch]$LiveOllama,

    [Parameter()]
    [string]$ConfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Path $PSScriptRoot -Parent
$manifestPath = Join-Path -Path $repoRoot -ChildPath 'src\JarvisOps.psd1'
Import-Module -Name $manifestPath -Force

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path -Path $repoRoot -ChildPath 'orchestrator.json'
}

Write-Output '=== Vortex Stack Wiring Preflight ==='

# 1. orchestrator.json validation
try {
    $cfg = Get-OrchConfig -Path $ConfigPath
    Write-Output "[OK] Config loaded: $($cfg._Source)"
}
catch {
    Write-Output "[FAIL] Config load failed: $($_.Exception.Message)"
    exit 1
}

# 2. Local Ollama reachability + model check
$ollamaModel = [string]$cfg.agents.profiles.ollama_local.model
$ollamaAvailable = $false
try {
    $tags = Invoke-RestMethod -Uri 'http://localhost:11434/api/tags' -Method Get -TimeoutSec 3
    $modelNames = @($tags.models | ForEach-Object { [string]$_.name })
    $hasModel = @($modelNames | Where-Object { $_ -eq $ollamaModel -or $_ -like "${ollamaModel}*" }).Count -gt 0
    if ($hasModel) {
        $ollamaAvailable = $true
        Write-Output "[OK] Ollama reachable and lists model '$ollamaModel'."
    }
    else {
        Write-Output "[MISSING] Ollama reachable, but model '$ollamaModel' not found. Found: $($modelNames -join ', ')"
    }
}
catch {
    Write-Output "[MISSING] Ollama not reachable at http://localhost:11434/api/tags ($($_.Exception.Message))"
}

# 3. CLI tools on PATH
foreach ($tool in @('agy', 'opencode', 'herdr', 'gh', 'git')) {
    $cmd = Get-Command -Name $tool -ErrorAction SilentlyContinue
    if ($null -ne $cmd) {
        Write-Output "[OK] $tool -> $($cmd.Source)"
    }
    else {
        Write-Output "[MISSING] $tool not found on PATH"
    }
}

# 4. Optional live Ollama triage ping
if ($LiveOllama) {
    if (-not $ollamaAvailable) {
        Write-Output '[SKIP] -LiveOllama requested, but local Ollama model is unavailable.'
    }
    else {
        Write-Output "[INFO] Sending live triage probe to '$ollamaModel'..."
        $probe = Invoke-OpenAIAgentEndpoint -AgentProfile $cfg.agents.profiles.ollama_local -ProfileName 'ollama_local' -Prompt 'Reply with OK' -TimeoutSeconds 60
        if ($probe.Success) {
            Write-Output "[OK] Live Ollama reply ($($probe.DurationMs)ms): $($probe.Output.Trim())"
        }
        else {
            Write-Output "[FAIL] Live Ollama probe failed: $($probe.Error)"
        }
    }
}
