#Requires -Version 5.1
<#
.SYNOPSIS
    Loads and validates orchestrator.json configuration with safe defaults.
#>

$script:AllowedModes = @('guided', 'gated', 'auto')
$script:AllowedTtsBackends = @('piper', 'sapi', 'console')
$script:RequiredRoles = @('spec', 'planner', 'builder', 'critic')

function Get-DefaultOrchConfig {
    <#
    .SYNOPSIS
        Returns the default JarvisOps configuration object.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param()

    return [PSCustomObject]@{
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
        token_slasher = [PSCustomObject]@{
            max_spec_tokens  = 8000
            max_plan_tokens  = 12000
            max_build_tokens = 16000
            max_log_lines    = 40
            exclude_globs    = @('.git/*', 'node_modules/*', '.runs/*', '*.lock', 'dist/*')
        }
        tts = [PSCustomObject]@{
            enabled                  = $true
            backend                  = 'piper'
            piper_exe                = 'piper.exe'
            piper_model              = 'en_GB-alan-medium.onnx'
            ffmpeg_exe               = 'ffmpeg'
            voice_preset             = 'ultron'
            fallback_to_windows_sapi = $true
            quiet_hours              = @('23:00', '07:00')
            max_words                = 20
        }
    }
}

function Merge-OrchSection {
    <#
    .SYNOPSIS
        Copies missing properties from a default PSCustomObject into a target section.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Target,

        [Parameter(Mandatory)]
        [PSCustomObject]$Defaults
    )

    foreach ($prop in $Defaults.PSObject.Properties) {
        if (-not ($Target.PSObject.Properties.Name -contains $prop.Name)) {
            $Target | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
        }
    }
    return $Target
}

function Test-OrchConfig {
    <#
    .SYNOPSIS
        Validates a JarvisOps configuration object and returns validation errors, if any.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config
    )

    $errors = [System.Collections.Generic.List[string]]::new()

    if ($script:AllowedModes -notcontains $Config.general.default_mode) {
        $errors.Add("general.default_mode '$($Config.general.default_mode)' must be one of: $($script:AllowedModes -join ', ').")
    }
    if ($Config.general.max_retries_per_milestone -lt 0 -or $Config.general.max_retries_per_milestone -gt 10) {
        $errors.Add("general.max_retries_per_milestone must be between 0 and 10.")
    }
    if ($Config.general.max_parallel_tasks -lt 1 -or $Config.general.max_parallel_tasks -gt 16) {
        $errors.Add("general.max_parallel_tasks must be between 1 and 16.")
    }

    foreach ($role in $script:RequiredRoles) {
        if (-not ($Config.agents.roles.PSObject.Properties.Name -contains $role)) {
            $errors.Add("agents.roles is missing required role '$role'.")
            continue
        }
        $candidates = @($Config.agents.roles.$role)
        if ($candidates.Count -eq 0) {
            $errors.Add("agents.roles.$role must list at least one agent profile.")
        }
        foreach ($candidate in $candidates) {
            if (-not ($Config.agents.profiles.PSObject.Properties.Name -contains $candidate)) {
                $errors.Add("agents.roles.$role references unknown profile '$candidate'.")
            }
        }
    }

    foreach ($budgetField in @('max_spec_tokens', 'max_plan_tokens', 'max_build_tokens', 'max_log_lines')) {
        if ($Config.token_slasher.$budgetField -le 0) {
            $errors.Add("token_slasher.$budgetField must be greater than 0.")
        }
    }

    if ($script:AllowedTtsBackends -notcontains $Config.tts.backend) {
        $errors.Add("tts.backend '$($Config.tts.backend)' must be one of: $($script:AllowedTtsBackends -join ', ').")
    }
    if ($Config.tts.quiet_hours.Count -notin @(0, 2)) {
        $errors.Add("tts.quiet_hours must be empty or contain exactly [start, end].")
    }
    if ($Config.tts.max_words -le 0) {
        $errors.Add("tts.max_words must be greater than 0.")
    }

    return [PSCustomObject]@{
        IsValid = ($errors.Count -eq 0)
        Errors  = $errors.ToArray()
    }
}

function Get-OrchConfig {
    <#
    .SYNOPSIS
        Loads orchestrator.json, applies safe defaults for omitted keys, and validates the schema.
    .PARAMETER Path
        Optional path to orchestrator.json. Defaults to ./orchestrator.json.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [string]$Path
    )

    $explicit = -not [string]::IsNullOrWhiteSpace($Path)
    $resolvedPath = if ($explicit) { $Path } else { Join-Path -Path (Get-Location).Path -ChildPath 'orchestrator.json' }
    $defaults = Get-DefaultOrchConfig

    if (-not (Test-Path -Path $resolvedPath -PathType Leaf)) {
        if ($explicit) {
            throw [System.IO.FileNotFoundException]::new("Config file not found: $resolvedPath")
        }
        $defaults | Add-Member -NotePropertyName '_Source' -NotePropertyValue 'defaults' -Force
        return $defaults
    }

    $rawJson = Get-Content -Path $resolvedPath -Raw -Encoding UTF8
    $parsed = $rawJson | ConvertFrom-Json

    if ($null -eq $parsed) {
        throw [System.InvalidOperationException]::new("Config file is empty or invalid JSON: $resolvedPath")
    }

    foreach ($sectionName in @('general', 'agents', 'token_slasher', 'tts')) {
        if (-not ($parsed.PSObject.Properties.Name -contains $sectionName) -or $null -eq $parsed.$sectionName) {
            $parsed | Add-Member -NotePropertyName $sectionName -NotePropertyValue $defaults.$sectionName -Force
        }
        else {
            $null = Merge-OrchSection -Target $parsed.$sectionName -Defaults $defaults.$sectionName
        }
    }

    $validation = Test-OrchConfig -Config $parsed
    if (-not $validation.IsValid) {
        $joined = $validation.Errors -join ' '
        throw [System.ArgumentException]::new("Invalid orchestrator configuration: $joined")
    }

    $parsed | Add-Member -NotePropertyName '_Source' -NotePropertyValue $resolvedPath -Force
    return $parsed
}
