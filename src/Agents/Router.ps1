#Requires -Version 5.1
<#
.SYNOPSIS
    Free-tier model router with role alias resolution and automatic 429/timeout failover.
#>

function Resolve-OrchRoleName {
    <#
    .SYNOPSIS
        Normalizes role aliases (plan->planner, build->builder, review->critic).
        Triage is preserved as a first-class role.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Role
    )

    $normalized = $Role.Trim().ToLowerInvariant()
    switch ($normalized) {
        'plan' { return 'planner' }
        'build' { return 'builder' }
        'review' { return 'critic' }
        default { return $normalized }
    }
}

function Get-OrchRoleCandidate {
    <#
    .SYNOPSIS
        Returns the ordered list of agent profiles configured for a given role.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Role
    )

    $resolvedRole = Resolve-OrchRoleName -Role $Role
    if (-not ($Config.agents.roles.PSObject.Properties.Name -contains $resolvedRole)) {
        if ($resolvedRole -eq 'triage' -and ($Config.agents.roles.PSObject.Properties.Name -contains 'spec')) {
            $resolvedRole = 'spec'
        }
        else {
            throw [System.ArgumentException]::new("Role '$Role' (resolved: '$resolvedRole') is not defined in orchestrator.json agents.roles.")
        }
    }

    $candidates = [System.Collections.Generic.List[object]]::new()
    foreach ($profileName in @($Config.agents.roles.$resolvedRole)) {
        if (-not ($Config.agents.profiles.PSObject.Properties.Name -contains $profileName)) {
            continue
        }
        $candidates.Add([PSCustomObject]@{
                ProfileName = [string]$profileName
                Profile     = $Config.agents.profiles.$profileName
            })
    }

    return $candidates.ToArray()
}

function Invoke-AgentRole {
    <#
    .SYNOPSIS
        Routes a role invocation across its prioritized free-tier profiles with automatic failover.
    .DESCRIPTION
        Walks the role's configured priority list in orchestrator.json. If a provider hits
        HTTP 429, rate-limit, timeout, or non-zero exit code (or is blocked by auto-mode sandbox
        policy), it automatically fails over to the next candidate profile.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Role,

        [Parameter(Mandatory)]
        [string]$Prompt,

        [Parameter()]
        [string]$Mode = 'gated',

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

    $resolvedRole = Resolve-OrchRoleName -Role $Role
    $candidates = @(Get-OrchRoleCandidate -Config $Config -Role $resolvedRole)
    if ($candidates.Count -eq 0) {
        throw [System.InvalidOperationException]::new("No valid agent profiles configured for role '$resolvedRole'.")
    }

    $attempts = [System.Collections.Generic.List[object]]::new()
    $failoverCount = 0

    for ($i = 0; $i -lt $candidates.Count; $i++) {
        $candidate = $candidates[$i]
        $cliParams = @{
            AgentProfile     = $candidate.Profile
            Prompt           = $Prompt
            Role             = $resolvedRole
            Mode             = $Mode
            ProfileName      = $candidate.ProfileName
            WorkingDirectory = $WorkingDirectory
            Mock             = $Mock
            CliRunner        = $CliRunner
        }
        if ($PSBoundParameters.ContainsKey('TimeoutSeconds')) {
            $cliParams['TimeoutSeconds'] = $TimeoutSeconds
        }
        $result = Invoke-AgentCli @cliParams

        $attempts.Add([PSCustomObject]@{
                ProfileName    = $candidate.ProfileName
                Success        = $result.Success
                ExitCode       = $result.ExitCode
                IsRateLimited  = $result.IsRateLimited
                IsTimeout      = $result.IsTimeout
                SandboxApplied = $result.SandboxApplied
                Error          = $result.Error
            })

        if ($result.Success) {
            return [PSCustomObject]@{
                Success         = $true
                Role            = $resolvedRole
                SelectedProfile = $candidate.ProfileName
                UsedFallback    = ($i -gt 0)
                FailoverCount   = $failoverCount
                Output          = $result.Output
                Result          = $result
                Attempts        = $attempts.ToArray()
            }
        }

        if ($i -lt ($candidates.Count - 1)) {
            $failoverCount += 1
        }
    }

    return [PSCustomObject]@{
        Success         = $false
        Role            = $resolvedRole
        SelectedProfile = ''
        UsedFallback    = ($attempts.Count -gt 1)
        FailoverCount   = $failoverCount
        Output          = ''
        Result          = $null
        Attempts        = $attempts.ToArray()
    }
}
