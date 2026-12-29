#Requires -Version 5.1
<#
.SYNOPSIS
    GitHub CLI (gh) integration for issue intake and non-interactive PR creation.
#>

function Get-OrchGitHubIssue {
    <#
    .SYNOPSIS
        Fetches issue title, body, and labels via `gh issue view --json` (or returns mock data in -Mock mode).
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TaskId,

        [Parameter()]
        [switch]$Mock,

        [Parameter()]
        [scriptblock]$GhRunner
    )

    if ($Mock) {
        $title = "Mock task #${TaskId}: Add deterministic helper"
        $body = "Implement a small, well-tested helper function for task $TaskId with zero paid dependencies."
        $labels = @('enhancement', 'mock')
        return [PSCustomObject]@{
            Number   = $TaskId
            Title    = $title
            Body     = $body
            Labels   = $labels
            Text     = "$title`n`n$body`nLabels: $($labels -join ', ')"
            UsedMock = $true
        }
    }

    $rawJson = if ($null -ne $GhRunner) {
        & $GhRunner @('issue', 'view', $TaskId, '--json', 'number,title,body,labels')
    }
    else {
        $output = & gh issue view $TaskId --json number,title,body,labels 2>&1
        if ($LASTEXITCODE -ne 0) {
            $detail = ($output | ForEach-Object { $_.ToString() }) -join ' '
            throw [System.InvalidOperationException]::new("gh issue view $TaskId failed (exit $LASTEXITCODE): $detail")
        }
        ($output | ForEach-Object { $_.ToString() }) -join "`n"
    }

    $parsed = $rawJson | ConvertFrom-Json
    $labelNames = @()
    if ($parsed.PSObject.Properties.Name -contains 'labels' -and $null -ne $parsed.labels) {
        $labelNames = @($parsed.labels | ForEach-Object {
                if ($_ -is [string]) { $_ } elseif ($_.PSObject.Properties.Name -contains 'name') { [string]$_.name } else { $_.ToString() }
            })
    }

    $titleText = [string]$parsed.title
    $bodyText = [string]$parsed.body
    return [PSCustomObject]@{
        Number   = [string]$parsed.number
        Title    = $titleText
        Body     = $bodyText
        Labels   = $labelNames
        Text     = "$titleText`n`n$bodyText`nLabels: $($labelNames -join ', ')"
        UsedMock = $false
    }
}

function Publish-OrchPullRequest {
    <#
    .SYNOPSIS
        Pushes the task branch and opens a PR non-interactively via `gh pr create`
        (skips network calls cleanly in -Mock mode).
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TaskId,

        [Parameter(Mandatory)]
        [string]$WorktreePath,

        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [string]$BodyPath,

        [Parameter()]
        [string]$BranchName = "orch/task-$TaskId",

        [Parameter()]
        [string]$BaseBranch,

        [Parameter()]
        [switch]$Draft,

        [Parameter()]
        [switch]$Mock,

        [Parameter()]
        [scriptblock]$GhRunner
    )

    if ($Mock) {
        return [PSCustomObject]@{
            Created    = $true
            Url        = "mock://pr/task-$TaskId"
            Title      = $Title
            BranchName = $BranchName
            UsedMock   = $true
        }
    }

    if (-not (Test-Path -Path $BodyPath -PathType Leaf)) {
        throw [System.IO.FileNotFoundException]::new("PR body file not found: '$BodyPath'.")
    }

    $pushOutput = & git -C $WorktreePath push -u origin HEAD 2>&1
    if ($LASTEXITCODE -ne 0) {
        $detail = ($pushOutput | ForEach-Object { $_.ToString() }) -join ' '
        throw [System.InvalidOperationException]::new("git push failed (exit $LASTEXITCODE): $detail")
    }

    $ghArgs = @('pr', 'create', '--title', $Title, '--body-file', $BodyPath)
    if (-not [string]::IsNullOrWhiteSpace($BaseBranch)) {
        $ghArgs += @('--base', $BaseBranch)
    }
    if ($Draft) {
        $ghArgs += '--draft'
    }

    $prUrl = if ($null -ne $GhRunner) {
        (& $GhRunner $ghArgs | ForEach-Object { $_.ToString() }) -join ''
    }
    else {
        $prOutput = & gh @ghArgs 2>&1
        if ($LASTEXITCODE -ne 0) {
            $detail = ($prOutput | ForEach-Object { $_.ToString() }) -join ' '
            throw [System.InvalidOperationException]::new("gh pr create failed (exit $LASTEXITCODE): $detail")
        }
        (($prOutput | ForEach-Object { $_.ToString() }) -join "`n").Trim()
    }

    return [PSCustomObject]@{
        Created    = $true
        Url        = $prUrl.Trim()
        Title      = $Title
        BranchName = $BranchName
        UsedMock   = $false
    }
}
