#Requires -Version 5.1
<#
.SYNOPSIS
    Git worktree isolation, lightweight checkpoint commits, diffs, and auto-rollback.
#>

function Invoke-OrchGit {
    <#
    .SYNOPSIS
        Executes a git command in the given directory and throws on non-zero exit code.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]]$Arguments,

        [Parameter()]
        [string]$WorkingDirectory = (Get-Location).Path,

        [Parameter()]
        [switch]$AllowFailure
    )

    $gitArgs = @('-C', $WorkingDirectory) + $Arguments
    $output = & git @gitArgs 2>&1
    $exitCode = $LASTEXITCODE

    if ($exitCode -ne 0 -and -not $AllowFailure) {
        $detail = ($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
        throw [System.InvalidOperationException]::new("git $($Arguments -join ' ') failed (exit $exitCode): $detail")
    }

    return [PSCustomObject]@{
        ExitCode = $exitCode
        Output   = @($output | ForEach-Object { $_.ToString() })
    }
}

function New-OrchWorktree {
    <#
    .SYNOPSIS
        Creates an isolated Git worktree and branch orch/task-<TaskId> under WorktreeRoot.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TaskId,

        [Parameter()]
        [string]$RepoRoot = (Get-Location).Path,

        [Parameter()]
        [string]$WorktreeRoot = '../.worktrees',

        [Parameter()]
        [string]$BaseRef = 'HEAD'
    )

    $branchName = "orch/task-$TaskId"
    $resolvedRoot = if ([System.IO.Path]::IsPathRooted($WorktreeRoot)) {
        $WorktreeRoot
    }
    else {
        [System.IO.Path]::GetFullPath((Join-Path -Path $RepoRoot -ChildPath $WorktreeRoot))
    }

    if (-not (Test-Path -Path $resolvedRoot -PathType Container)) {
        $null = New-Item -Path $resolvedRoot -ItemType Directory -Force
    }

    $worktreePath = Join-Path -Path $resolvedRoot -ChildPath "task-$TaskId"
    if (Test-Path -Path $worktreePath) {
        throw [System.InvalidOperationException]::new("Worktree path already exists: '$worktreePath'.")
    }

    if (-not $PSCmdlet.ShouldProcess($worktreePath, "Create Git worktree on branch '$branchName'")) {
        return $null
    }

    $branchCheck = Invoke-OrchGit -WorkingDirectory $RepoRoot -Arguments @('show-ref', '--verify', '--quiet', "refs/heads/$branchName") -AllowFailure
    if ($branchCheck.ExitCode -eq 0) {
        $null = Invoke-OrchGit -WorkingDirectory $RepoRoot -Arguments @('worktree', 'add', $worktreePath, $branchName)
    }
    else {
        $null = Invoke-OrchGit -WorkingDirectory $RepoRoot -Arguments @('worktree', 'add', '-b', $branchName, $worktreePath, $BaseRef)
    }

    return [PSCustomObject]@{
        TaskId       = $TaskId
        BranchName   = $branchName
        WorktreePath = $worktreePath
        Created      = $true
    }
}

function Remove-OrchWorktree {
    <#
    .SYNOPSIS
        Safely removes an isolated task worktree and optionally deletes its branch.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TaskId,

        [Parameter()]
        [string]$RepoRoot = (Get-Location).Path,

        [Parameter()]
        [string]$WorktreeRoot = '../.worktrees',

        [Parameter()]
        [switch]$DeleteBranch,

        [Parameter()]
        [switch]$Force
    )

    $branchName = "orch/task-$TaskId"
    $resolvedRoot = if ([System.IO.Path]::IsPathRooted($WorktreeRoot)) {
        $WorktreeRoot
    }
    else {
        [System.IO.Path]::GetFullPath((Join-Path -Path $RepoRoot -ChildPath $WorktreeRoot))
    }

    $worktreePath = Join-Path -Path $resolvedRoot -ChildPath "task-$TaskId"
    if (-not $PSCmdlet.ShouldProcess($worktreePath, "Remove Git worktree for task '$TaskId'")) {
        return
    }
    if (Test-Path -Path $worktreePath) {
        $removeArgs = @('worktree', 'remove')
        if ($Force) {
            $removeArgs += '--force'
        }
        $removeArgs += $worktreePath
        $null = Invoke-OrchGit -WorkingDirectory $RepoRoot -Arguments $removeArgs
    }

    if ($DeleteBranch) {
        $deleteFlag = if ($Force) { '-D' } else { '-d' }
        $null = Invoke-OrchGit -WorkingDirectory $RepoRoot -Arguments @('branch', $deleteFlag, $branchName)
    }
}

function New-OrchCheckpoint {
    <#
    .SYNOPSIS
        Creates a lightweight Git checkpoint commit after a passing milestone.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$WorktreePath,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Label
    )

    if (-not $PSCmdlet.ShouldProcess($WorktreePath, "Create checkpoint commit '$Label'")) {
        return $null
    }

    $null = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments @('add', '-A')
    $statusResult = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments @('status', '--porcelain')

    $created = $false
    if ($statusResult.Output.Count -gt 0) {
        $null = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments @('commit', '-m', "checkpoint: $Label")
        $created = $true
    }

    $headResult = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments @('rev-parse', 'HEAD')
    $commitHash = ($headResult.Output -join '').Trim()

    return [PSCustomObject]@{
        Label     = $Label
        Commit    = $commitHash
        Created   = $created
        Timestamp = [DateTime]::UtcNow.ToString('o')
    }
}

function Invoke-OrchRollback {
    <#
    .SYNOPSIS
        Hard-resets a worktree to the last green checkpoint commit and removes untracked files.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$WorktreePath,

        [Parameter()]
        [string]$TargetCommit = 'HEAD'
    )

    $null = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments @('reset', '--hard', $TargetCommit)
    $null = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments @('clean', '-fd')
    $headResult = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments @('rev-parse', 'HEAD')
    $commitHash = ($headResult.Output -join '').Trim()

    return [PSCustomObject]@{
        WorktreePath = $WorktreePath
        Commit       = $commitHash
        RolledBack   = $true
    }
}

function Get-OrchChangedFiles {
    <#
    .SYNOPSIS
        Returns sorted, deduplicated changed/added/untracked file paths in a worktree.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Function name specified by blueprint.')]
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$WorktreePath,

        [Parameter()]
        [string]$BaseRef
    )

    $files = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    if (-not [string]::IsNullOrWhiteSpace($BaseRef)) {
        $baseDiff = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments @('diff', '--name-only', $BaseRef)
        foreach ($line in $baseDiff.Output) {
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                $null = $files.Add($line.Trim())
            }
        }
    }
    else {
        foreach ($diffArgs in @(
                @('diff', '--name-only'),
                @('diff', '--name-only', '--cached'),
                @('ls-files', '--others', '--exclude-standard')
            )) {
            $res = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments $diffArgs
            foreach ($line in $res.Output) {
                if (-not [string]::IsNullOrWhiteSpace($line)) {
                    $null = $files.Add($line.Trim())
                }
            }
        }
    }

    return @($files | Sort-Object)
}

function Get-OrchCompactDiff {
    <#
    .SYNOPSIS
        Returns a compact unified diff (git diff -U3) for a worktree.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$WorktreePath,

        [Parameter()]
        [string]$BaseRef
    )

    $diffArgs = if (-not [string]::IsNullOrWhiteSpace($BaseRef)) {
        @('diff', '-U3', $BaseRef)
    }
    else {
        @('diff', '-U3', 'HEAD')
    }

    $res = Invoke-OrchGit -WorkingDirectory $WorktreePath -Arguments $diffArgs
    return ($res.Output -join [Environment]::NewLine)
}
