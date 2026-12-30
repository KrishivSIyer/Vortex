#Requires -Version 5.1
<#
.SYNOPSIS
    Launches the Vortex Mission Control local Web UI server.
.DESCRIPTION
    Verifies that Node.js is available on PATH, sets VORTEX_WEB_PORT, opens the
    local dashboard URL in the default browser unless -NoBrowser is specified,
    and starts web\server.mjs bound strictly to 127.0.0.1.
.EXAMPLE
    .\scripts\Start-VortexWeb.ps1
.EXAMPLE
    .\scripts\Start-VortexWeb.ps1 -Port 8090 -NoBrowser
#>

[CmdletBinding()]
param(
    [Parameter()]
    [ValidateRange(1, 65535)]
    [int]$Port = 8080,

    [Parameter()]
    [switch]$NoBrowser
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$nodeCmd = Get-Command -Name 'node' -ErrorAction SilentlyContinue
if ($null -eq $nodeCmd) {
    throw 'Node.js ("node") was not found on PATH. Install Node.js 18+ to run Vortex Mission Control.'
}

$repoRoot = Split-Path -Path $PSScriptRoot -Parent
$serverPath = Join-Path -Path $repoRoot -ChildPath 'web\server.mjs'
if (-not (Test-Path -Path $serverPath)) {
    throw "Vortex Web UI server not found at '$serverPath'."
}

$env:VORTEX_WEB_PORT = [string]$Port
$url = "http://127.0.0.1:$Port"

if (-not $NoBrowser) {
    Start-Process -FilePath $url | Out-Null
}

Write-Output "Starting Vortex Mission Control at $url ..."
& $nodeCmd.Source $serverPath
