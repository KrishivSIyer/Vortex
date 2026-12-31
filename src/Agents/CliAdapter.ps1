#Requires -Version 5.1
<#
.SYNOPSIS
    Pluggable agent CLI, OpenAI-compatible REST endpoint, and zero-token Mock adapter.
#>

function Test-AgentRateLimitError {
    <#
    .SYNOPSIS
        Detects HTTP 429, rate-limit, quota exhaustion, or timeout errors in output text.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Text
    )

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $false
    }

    $pattern = '(?i)\b(429|rate[_\s-]?limit|too many requests|quota exceeded|resource[_\s-]?exhausted|timed?\s*out)\b'
    return ($Text -match $pattern)
}

function Get-AgentPromptTemplate {
    <#
    .SYNOPSIS
        Loads the structured markdown prompt template for a given orchestrator role.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Role,

        [Parameter()]
        [string]$PromptsRoot
    )

    if ([string]::IsNullOrWhiteSpace($PromptsRoot)) {
        $repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
        $PromptsRoot = Join-Path -Path $repoRoot -ChildPath 'prompts'
    }

    $fileMap = @{
        'spec'    = 'spec.md'
        'triage'  = 'spec.md'
        'plan'    = 'planner.md'
        'planner' = 'planner.md'
        'build'   = 'builder.md'
        'builder' = 'builder.md'
        'review'  = 'critic.md'
        'critic'  = 'critic.md'
    }

    $key = $Role.Trim().ToLowerInvariant()
    if (-not $fileMap.ContainsKey($key)) {
        throw [System.ArgumentException]::new("Unknown agent role '$Role' for prompt template lookup.")
    }

    $templatePath = Join-Path -Path $PromptsRoot -ChildPath $fileMap[$key]
    if (-not (Test-Path -Path $templatePath -PathType Leaf)) {
        throw [System.IO.FileNotFoundException]::new("Prompt template not found: '$templatePath'.")
    }

    return (Get-Content -Path $templatePath -Raw -Encoding UTF8)
}

function Invoke-MockAgentAdapter {
    <#
    .SYNOPSIS
        Zero-token deterministic mock adapter for --mock dry runs and automated tests.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$Role,

        [Parameter()]
        [string]$ProfileName = 'mock',

        [Parameter()]
        [bool]$SandboxApplied = $false
    )

    $key = $Role.Trim().ToLowerInvariant()
    $output = switch ($key) {
        { $_ -in @('spec', 'triage') } {
            "## Goal`nMock specification generated cleanly.`n`n## Acceptance Criteria`n- Behavior matches task requirements.`n- All Pester tests and ScriptAnalyzer checks pass.`n`n## Non-Goals`n- No unrelated refactors.`n`n## Safety Notes`n- No sensitive files targeted."
        }
        { $_ -in @('plan', 'planner') } {
            "### M1: Implement requested change`n- Files: src/Example.ps1`n- Verification: Invoke-Pester`n`n### M2: Add unit tests`n- Files: tests/Example.Tests.ps1`n- Verification: Invoke-Pester"
        }
        { $_ -in @('build', 'builder') } {
            'Mock build completed for assigned milestone. Ready for verification gate.'
        }
        { $_ -in @('review', 'critic') } {
            "VERDICT: APPROVE`n- Diff satisfies mock SPEC.md acceptance criteria.`n- No safety or dependency violations detected."
        }
        default {
            "Mock response for role '$Role'."
        }
    }

    return [PSCustomObject]@{
        Success        = $true
        Output         = $output
        Error          = ''
        ExitCode       = 0
        IsRateLimited  = $false
        IsTimeout      = $false
        ProfileName    = $ProfileName
        Command        = 'mock'
        UsedMock       = $true
        SandboxApplied = $SandboxApplied
        DurationMs     = 0
    }
}

function Invoke-OpenAIAgentEndpoint {
    <#
    .SYNOPSIS
        Calls an OpenAI-compatible chat completions REST endpoint (Ollama, OpenRouter, Groq).
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [object]$AgentProfile,

        [Parameter(Mandatory)]
        [string]$Prompt,

        [Parameter()]
        [string]$ProfileName = '',

        [Parameter()]
        [int]$TimeoutSeconds = 120,

        [Parameter()]
        [bool]$SandboxApplied = $false
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $endpoint = ([string]$AgentProfile.endpoint).TrimEnd('/')
    if ($endpoint -notmatch '/chat/completions$') {
        $endpoint = "$endpoint/chat/completions"
    }
    $model = if ($AgentProfile.PSObject.Properties.Name -contains 'model') { [string]$AgentProfile.model } else { 'default' }
    $headers = @{ 'Content-Type' = 'application/json' }

    if ($AgentProfile.PSObject.Properties.Name -contains 'api_key_env' -and -not [string]::IsNullOrWhiteSpace([string]$AgentProfile.api_key_env)) {
        $envName = [string]$AgentProfile.api_key_env
        $apiKey = [Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($apiKey)) {
            $headers['Authorization'] = "Bearer $apiKey"
        }
    }

    $body = @{
        model    = $model
        messages = @(
            @{ role = 'user'; content = $Prompt }
        )
    } | ConvertTo-Json -Depth 6

    try {
        $response = Invoke-RestMethod -Uri $endpoint -Method Post -Headers $headers -Body $body -TimeoutSec $TimeoutSeconds
        $stopwatch.Stop()
        $content = [string]$response.choices[0].message.content
        return [PSCustomObject]@{
            Success        = $true
            Output         = $content
            Error          = ''
            ExitCode       = 0
            IsRateLimited  = $false
            IsTimeout      = $false
            ProfileName    = $ProfileName
            Command        = $endpoint
            UsedMock       = $false
            SandboxApplied = $SandboxApplied
            DurationMs     = [int]$stopwatch.ElapsedMilliseconds
        }
    }
    catch {
        $stopwatch.Stop()
        $errMsg = $_.Exception.Message
        $isRateLimited = (Test-AgentRateLimitError -Text $errMsg)
        $isTimeout = ($errMsg -match '(?i)timed?\s*out')
        return [PSCustomObject]@{
            Success        = $false
            Output         = ''
            Error          = $errMsg
            ExitCode       = if ($isRateLimited) { 429 } else { 1 }
            IsRateLimited  = $isRateLimited
            IsTimeout      = $isTimeout
            ProfileName    = $ProfileName
            Command        = $endpoint
            UsedMock       = $false
            SandboxApplied = $SandboxApplied
            DurationMs     = [int]$stopwatch.ElapsedMilliseconds
        }
    }
}

function Invoke-AgentCli {
    <#
    .SYNOPSIS
        Executes an agent profile via Mock, OpenAI-compatible REST endpoint, or external CLI
        with timeout protection, sandbox enforcement for auto mode, and rate-limit detection.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [object]$AgentProfile,

        [Parameter(Mandatory)]
        [string]$Prompt,

        [Parameter()]
        [string]$Role = 'builder',

        [Parameter()]
        [string]$Mode = 'gated',

        [Parameter()]
        [string]$ProfileName = '',

        [Parameter()]
        [string]$WorkingDirectory = (Get-Location).Path,

        [Parameter()]
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds = 120,

        [Parameter()]
        [switch]$Mock,

        [Parameter()]
        [scriptblock]$CliRunner
    )

    $normalizedMode = $Mode.Trim().ToLowerInvariant()
    $hasSandboxFlag = ($AgentProfile.PSObject.Properties.Name -contains 'sandbox_capable') -and ($AgentProfile.sandbox_capable -eq $true)
    $sandboxApplied = $false

    if ($normalizedMode -eq 'auto') {
        if (-not $hasSandboxFlag) {
            return [PSCustomObject]@{
                Success        = $false
                Output         = ''
                Error          = "Agent profile '$ProfileName' is not sandbox_capable and is blocked in auto mode."
                ExitCode       = 126
                IsRateLimited  = $false
                IsTimeout      = $false
                ProfileName    = $ProfileName
                Command        = if ($AgentProfile.PSObject.Properties.Name -contains 'command') { [string]$AgentProfile.command } else { '' }
                UsedMock       = $false
                SandboxApplied = $false
                DurationMs     = 0
            }
        }
        $sandboxApplied = $true
    }

    if ($Mock) {
        return Invoke-MockAgentAdapter -Role $Role -ProfileName $ProfileName -SandboxApplied $sandboxApplied
    }

    $hasEndpoint = ($AgentProfile.PSObject.Properties.Name -contains 'endpoint') -and (-not [string]::IsNullOrWhiteSpace([string]$AgentProfile.endpoint))
    if ($hasEndpoint -and $null -eq $CliRunner) {
        return Invoke-OpenAIAgentEndpoint -AgentProfile $AgentProfile -Prompt $Prompt -ProfileName $ProfileName -TimeoutSeconds $TimeoutSeconds -SandboxApplied $sandboxApplied
    }

    $command = if ($AgentProfile.PSObject.Properties.Name -contains 'command') { [string]$AgentProfile.command } else { '' }
    $effectiveTimeout = if ($PSBoundParameters.ContainsKey('TimeoutSeconds')) {
        $TimeoutSeconds
    }
    elseif ($AgentProfile.PSObject.Properties.Name -contains 'timeout_sec' -and [int]$AgentProfile.timeout_sec -gt 0) {
        [int]$AgentProfile.timeout_sec
    }
    else {
        $TimeoutSeconds
    }

    $cliArgs = [System.Collections.Generic.List[string]]::new()
    if ($AgentProfile.PSObject.Properties.Name -contains 'args' -and $null -ne $AgentProfile.args) {
        foreach ($extraArg in @($AgentProfile.args)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$extraArg)) {
                $cliArgs.Add([string]$extraArg)
            }
        }
    }
    if ($sandboxApplied) {
        $sandboxArg = if ($AgentProfile.PSObject.Properties.Name -contains 'sandbox_flag' -and -not [string]::IsNullOrWhiteSpace([string]$AgentProfile.sandbox_flag)) {
            [string]$AgentProfile.sandbox_flag
        }
        else {
            '--sandbox'
        }
        $cliArgs.Add($sandboxArg)
    }

    if ($AgentProfile.PSObject.Properties.Name -contains 'model' -and -not [string]::IsNullOrWhiteSpace([string]$AgentProfile.model)) {
        $cliArgs.Add('--model')
        $cliArgs.Add([string]$AgentProfile.model)
    }

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    if ($null -ne $CliRunner) {
        $runnerResult = & $CliRunner $ProfileName $command $cliArgs.ToArray() $Prompt $sandboxApplied
        $stopwatch.Stop()
        $outText = if ($runnerResult.PSObject.Properties.Name -contains 'Output') { [string]$runnerResult.Output } else { '' }
        $errText = if ($runnerResult.PSObject.Properties.Name -contains 'Error') { [string]$runnerResult.Error } else { '' }
        $exitCode = if ($runnerResult.PSObject.Properties.Name -contains 'ExitCode') { [int]$runnerResult.ExitCode } else { 0 }
        $combined = "$outText`n$errText"
        $isRateLimited = (Test-AgentRateLimitError -Text $combined) -or ($exitCode -eq 429)
        $isTimeout = ($combined -match '(?i)timed?\s*out')
        return [PSCustomObject]@{
            Success        = ($exitCode -eq 0)
            Output         = $outText
            Error          = $errText
            ExitCode       = $exitCode
            IsRateLimited  = $isRateLimited
            IsTimeout      = $isTimeout
            ProfileName    = $ProfileName
            Command        = $command
            UsedMock       = $false
            SandboxApplied = $sandboxApplied
            DurationMs     = [int]$stopwatch.ElapsedMilliseconds
        }
    }

    if ([string]::IsNullOrWhiteSpace($command)) {
        return [PSCustomObject]@{
            Success        = $false
            Output         = ''
            Error          = "Agent profile '$ProfileName' defines neither 'command' nor 'endpoint'."
            ExitCode       = 1
            IsRateLimited  = $false
            IsTimeout      = $false
            ProfileName    = $ProfileName
            Command        = ''
            UsedMock       = $false
            SandboxApplied = $sandboxApplied
            DurationMs     = 0
        }
    }
$promptFlag = if ($AgentProfile.PSObject.Properties.Name -contains 'prompt_flag' -and -not [string]::IsNullOrWhiteSpace([string]$AgentProfile.prompt_flag)) {
        [string]$AgentProfile.prompt_flag
    }
    else { '' }

    $resolvedCommand = $command
    $cmdInfo = Get-Command -Name $command -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -match '\.(exe|cmd|bat)$' } |
        Select-Object -First 1
    if ($null -ne $cmdInfo) {
        $resolvedCommand = $cmdInfo.Source
    }

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $resolvedCommand
    if (-not [string]::IsNullOrWhiteSpace($promptFlag)) {
        foreach ($a in $cliArgs) { $psi.ArgumentList.Add($a) }
        $psi.ArgumentList.Add($promptFlag)
        $psi.ArgumentList.Add($Prompt)
    }
    else {
        $psi.Arguments = ($cliArgs | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' '
    }
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.RedirectStandardInput = [string]::IsNullOrWhiteSpace($promptFlag)
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi

    try {
        $null = $proc.Start()
        if ([string]::IsNullOrWhiteSpace($promptFlag)) {
            $proc.StandardInput.Write($Prompt)
            $proc.StandardInput.Close()
        }

        $stdoutLines = [System.Collections.Generic.List[string]]::new()
        $stderrLines = [System.Collections.Generic.List[string]]::new()
        $stdoutTask = $proc.StandardOutput.ReadLineAsync()
        $stderrTask = $proc.StandardError.ReadLineAsync()
        $deadline = [DateTime]::UtcNow.AddSeconds($effectiveTimeout)

        while ($null -ne $stdoutTask -or $null -ne $stderrTask) {
            if (-not $proc.HasExited -and [DateTime]::UtcNow -ge $deadline) {
                try { $proc.Kill() } catch { $null = $_ }
                $stopwatch.Stop()
                return [PSCustomObject]@{
                    Success        = $false
                    Output         = ($stdoutLines -join "`n").TrimEnd()
                    Error          = "Agent CLI '$command' timed out after ${effectiveTimeout}s."
                    ExitCode       = 124
                    IsRateLimited  = $false
                    IsTimeout      = $true
                    ProfileName    = $ProfileName
                    Command        = $command
                    UsedMock       = $false
                    SandboxApplied = $sandboxApplied
                    DurationMs     = [int]$stopwatch.ElapsedMilliseconds
                }
            }

            $didWork = $false
            if ($null -ne $stdoutTask -and $stdoutTask.IsCompleted) {
                $didWork = $true
                $line = $stdoutTask.GetAwaiter().GetResult()
                if ($null -eq $line) {
                    $stdoutTask = $null
                }
                else {
                    $stdoutLines.Add($line)
                    if (-not [string]::IsNullOrWhiteSpace($line)) {
                        [Console]::Out.WriteLine("[AGENT:$ProfileName] $line")
                        [Console]::Out.Flush()
                    }
                    $stdoutTask = $proc.StandardOutput.ReadLineAsync()
                }
            }

            if ($null -ne $stderrTask -and $stderrTask.IsCompleted) {
                $didWork = $true
                $errLine = $stderrTask.GetAwaiter().GetResult()
                if ($null -eq $errLine) {
                    $stderrTask = $null
                }
                else {
                    $stderrLines.Add($errLine)
                    if (-not [string]::IsNullOrWhiteSpace($errLine)) {
                        [Console]::Out.WriteLine("[AGENT:$ProfileName:err] $errLine")
                        [Console]::Out.Flush()
                    }
                    $stderrTask = $proc.StandardError.ReadLineAsync()
                }
            }

            if (-not $didWork) {
                Start-Sleep -Milliseconds 40
            }
        }

        if (-not $proc.HasExited) {
            $remainingMs = [int][Math]::Max(100, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
            $null = $proc.WaitForExit($remainingMs)
        }

        $stdout = ($stdoutLines -join "`n")
        $stderr = ($stderrLines -join "`n")
        $exitCode = $proc.ExitCode
        $stopwatch.Stop()
        $combined = "$stdout`n$stderr"
        $isRateLimited = (Test-AgentRateLimitError -Text $combined) -or ($exitCode -eq 429)

        return [PSCustomObject]@{
            Success        = ($exitCode -eq 0)
            Output         = $stdout.TrimEnd()
            Error          = $stderr.TrimEnd()
            ExitCode       = $exitCode
            IsRateLimited  = $isRateLimited
            IsTimeout      = $false
            ProfileName    = $ProfileName
            Command        = $command
            UsedMock       = $false
            SandboxApplied = $sandboxApplied
            DurationMs     = [int]$stopwatch.ElapsedMilliseconds
        }
    }
    catch {
        $stopwatch.Stop()
        $errMsg = $_.Exception.Message
        return [PSCustomObject]@{
            Success        = $false
            Output         = ''
            Error          = $errMsg
            ExitCode       = 1
            IsRateLimited  = (Test-AgentRateLimitError -Text $errMsg)
            IsTimeout      = $false
            ProfileName    = $ProfileName
            Command        = $command
            UsedMock       = $false
            SandboxApplied = $sandboxApplied
            DurationMs     = [int]$stopwatch.ElapsedMilliseconds
        }
    }
    finally {
        $proc.Dispose()
    }
}