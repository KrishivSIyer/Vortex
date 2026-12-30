#Requires -Version 5.1
<#
.SYNOPSIS
    Run state machine and atomic JSON persistence under .runs/task-<id>/state.json.
#>

$script:AllowedPhases = @(
    'INTAKE'
    'SPEC'
    'PLAN'
    'APPROVAL'
    'BUILD'
    'VERIFY'
    'CRITIC'
    'HANDOFF'
    'DONE'
    'REJECTED'
    'FAILED'
)

$script:AllowedRunModes = @('guided', 'gated', 'auto')

function Get-RunStateFilePath {
    <#
    .SYNOPSIS
        Computes the state.json path for a given task ID.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TaskId,

        [Parameter()]
        [string]$RunsRoot = '.runs'
    )

    $taskDir = Join-Path -Path $RunsRoot -ChildPath "task-$TaskId"
    return Join-Path -Path $taskDir -ChildPath 'state.json'
}

function Save-RunStateObject {
    <#
    .SYNOPSIS
        Atomically writes a run state object to disk as UTF-8 JSON.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$State,

        [Parameter(Mandatory)]
        [string]$StatePath
    )

    $dir = Split-Path -Path $StatePath -Parent
    if (-not (Test-Path -Path $dir -PathType Container)) {
        $null = New-Item -Path $dir -ItemType Directory -Force
    }

    $tempPath = "$StatePath.tmp"
    $json = $State | ConvertTo-Json -Depth 10
    Set-Content -Path $tempPath -Value $json -Encoding UTF8
    Move-Item -Path $tempPath -Destination $StatePath -Force
}

function Initialize-RunState {
    <#
    .SYNOPSIS
        Creates initial persistent state for a task at .runs/task-<id>/state.json.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TaskId,

        [Parameter(Mandatory)]
        [ValidateSet('guided', 'gated', 'auto')]
        [string]$RequestedMode,

        [Parameter()]
        [string]$EffectiveMode,

        [Parameter()]
        [string]$Phase = 'INTAKE',

        [Parameter()]
        [string]$WorktreePath = '',

        [Parameter()]
        [string]$BranchName = '',

        [Parameter()]
        [string]$RunsRoot = '.runs',

        [Parameter()]
        [switch]$Force
    )

    if ($script:AllowedPhases -notcontains $Phase.ToUpperInvariant()) {
        throw [System.ArgumentException]::new("Invalid phase '$Phase'. Allowed: $($script:AllowedPhases -join ', ').")
    }

    $resolvedEffective = if ([string]::IsNullOrWhiteSpace($EffectiveMode)) { $RequestedMode } else { $EffectiveMode.ToLowerInvariant() }
    if ($script:AllowedRunModes -notcontains $resolvedEffective) {
        throw [System.ArgumentException]::new("Invalid effective_mode '$resolvedEffective'. Allowed: $($script:AllowedRunModes -join ', ').")
    }

    $statePath = Get-RunStateFilePath -TaskId $TaskId -RunsRoot $RunsRoot
    if ((Test-Path -Path $statePath -PathType Leaf) -and -not $Force) {
        throw [System.InvalidOperationException]::new("Run state already exists for task '$TaskId' at '$statePath'. Use -Force to overwrite.")
    }

    $now = [DateTime]::UtcNow.ToString('o')
    $resolvedBranch = if ([string]::IsNullOrWhiteSpace($BranchName)) { "orch/task-$TaskId" } else { $BranchName }

    $state = [PSCustomObject]@{
        task_id           = $TaskId
        requested_mode    = $RequestedMode.ToLowerInvariant()
        effective_mode    = $resolvedEffective
        phase             = $Phase.ToUpperInvariant()
        current_milestone = $null
        retries           = 0
        token_metrics     = [PSCustomObject]@{
            raw_tokens     = 0
            slashed_tokens = 0
            percent_saved  = 0.0
        }
        checkpoints       = @()
        safety_downgrades = @()
        worktree_path     = $WorktreePath
        branch_name       = $resolvedBranch
        created_at        = $now
        updated_at        = $now
    }

    Save-RunStateObject -State $state -StatePath $statePath
    return $state
}

function Get-RunState {
    <#
    .SYNOPSIS
        Loads persistent run state for a task from .runs/task-<id>/state.json.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TaskId,

        [Parameter()]
        [string]$RunsRoot = '.runs'
    )

    $statePath = Get-RunStateFilePath -TaskId $TaskId -RunsRoot $RunsRoot
    if (-not (Test-Path -Path $statePath -PathType Leaf)) {
        throw [System.IO.FileNotFoundException]::new("Run state not found for task '$TaskId' at '$statePath'.")
    }

    $raw = Get-Content -Path $statePath -Raw -Encoding UTF8
    $state = $raw | ConvertFrom-Json

    if ($null -eq $state) {
        throw [System.InvalidOperationException]::new("Run state file is empty or invalid JSON: '$statePath'.")
    }

    return $state
}

function Update-RunState {
    <#
    .SYNOPSIS
        Updates one or more fields in a task's state.json and persists it atomically.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TaskId,

        [Parameter()]
        [string]$Phase,

        [Parameter()]
        [string]$EffectiveMode,

        [Parameter()]
        [string]$CurrentMilestone,

        [Parameter()]
        [int]$Retries = -1,

        [Parameter()]
        [object]$TokenMetrics,

        [Parameter()]
        [object]$AddCheckpoint,

        [Parameter()]
        [string]$AddSafetyDowngrade,

        [Parameter()]
        [string]$WorktreePath,

        [Parameter()]
        [string]$BranchName,

        [Parameter()]
        [string]$RunsRoot = '.runs'
    )

    if (-not $PSCmdlet.ShouldProcess("task-$TaskId", 'Update run state')) {
        return $null
    }

    $statePath = Get-RunStateFilePath -TaskId $TaskId -RunsRoot $RunsRoot
    $state = Get-RunState -TaskId $TaskId -RunsRoot $RunsRoot

    if (-not [string]::IsNullOrWhiteSpace($Phase)) {
        $upperPhase = $Phase.ToUpperInvariant()
        if ($script:AllowedPhases -notcontains $upperPhase) {
            throw [System.ArgumentException]::new("Invalid phase '$Phase'. Allowed: $($script:AllowedPhases -join ', ').")
        }
        $state.phase = $upperPhase
    }

    if (-not [string]::IsNullOrWhiteSpace($EffectiveMode)) {
        $lowerMode = $EffectiveMode.ToLowerInvariant()
        if ($script:AllowedRunModes -notcontains $lowerMode) {
            throw [System.ArgumentException]::new("Invalid effective_mode '$EffectiveMode'. Allowed: $($script:AllowedRunModes -join ', ').")
        }
        $state.effective_mode = $lowerMode
    }

    if ($PSBoundParameters.ContainsKey('CurrentMilestone')) {
        $state.current_milestone = $CurrentMilestone
    }

    if ($Retries -ge 0) {
        $state.retries = $Retries
    }

    if ($PSBoundParameters.ContainsKey('TokenMetrics') -and $null -ne $TokenMetrics) {
        $state.token_metrics = [PSCustomObject]$TokenMetrics
    }

    if ($PSBoundParameters.ContainsKey('AddCheckpoint') -and $null -ne $AddCheckpoint) {
        $existingCheckpoints = [System.Collections.Generic.List[object]]::new()
        foreach ($item in @($state.checkpoints)) {
            if ($null -ne $item) {
                $existingCheckpoints.Add($item)
            }
        }
        $existingCheckpoints.Add([PSCustomObject]$AddCheckpoint)
        $state.checkpoints = $existingCheckpoints.ToArray()
    }

    if (-not [string]::IsNullOrWhiteSpace($AddSafetyDowngrade)) {
        $existingDowngrades = [System.Collections.Generic.List[string]]::new()
        foreach ($item in @($state.safety_downgrades)) {
            if ($null -ne $item) {
                $existingDowngrades.Add([string]$item)
            }
        }
        $existingDowngrades.Add($AddSafetyDowngrade)
        $state.safety_downgrades = $existingDowngrades.ToArray()
    }

    if ($PSBoundParameters.ContainsKey('WorktreePath')) {
        $state.worktree_path = $WorktreePath
    }

    if ($PSBoundParameters.ContainsKey('BranchName')) {
        $state.branch_name = $BranchName
    }

    $state.updated_at = [DateTime]::UtcNow.ToString('o')
    Save-RunStateObject -State $state -StatePath $statePath
    return $state
}
