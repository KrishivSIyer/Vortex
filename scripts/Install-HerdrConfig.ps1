#Requires -Version 5.1
<#
.SYNOPSIS
    Copies config/herdr.config.toml to %APPDATA%\herdr\config.toml without overwriting
    unless -Force is specified.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Path $PSScriptRoot -Parent
$sourcePath = Join-Path -Path $repoRoot -ChildPath 'config\herdr.config.toml'
$targetDir = Join-Path -Path $env:APPDATA -ChildPath 'herdr'
$targetPath = Join-Path -Path $targetDir -ChildPath 'config.toml'

if (-not (Test-Path -Path $sourcePath -PathType Leaf)) {
    throw [System.IO.FileNotFoundException]::new("Herdr config template not found: '$sourcePath'.")
}

if (-not (Test-Path -Path $targetDir -PathType Container)) {
    $null = New-Item -Path $targetDir -ItemType Directory -Force
}

if ((Test-Path -Path $targetPath -PathType Leaf) -and -not $Force) {
    Write-Output "[SKIP] Herdr config already exists at '$targetPath'. Pass -Force to overwrite."
    return
}

Copy-Item -Path $sourcePath -Destination $targetPath -Force
Write-Output "[OK] Installed Herdr config to '$targetPath'."
