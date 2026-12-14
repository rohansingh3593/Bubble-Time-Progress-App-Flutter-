<#
.SYNOPSIS
Cleans ignored files in this checkout.

.PARAMETER Mode
Half removes generated build output, selected caches, and ignored logs while
preserving local setup and reports. Full removes Git-ignored files throughout
the checkout, including local setup, signing files, and private data.

.PARAMETER AdditionalPath
Explicit Git-visible untracked files to remove, given as repository-relative paths.

.EXAMPLE
.\script\clean_up.ps1 -WhatIf

.EXAMPLE
.\script\clean_up.ps1 -Mode Full -WhatIf

.EXAMPLE
.\script\clean_up.ps1 -AdditionalPath 'scratch.txt' -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet('Half', 'Full')] [string]$Mode = 'Half',
    [string[]]$AdditionalPath = @(),
    [Parameter(DontShow)] [switch]$DeepScan
)

$ErrorActionPreference = 'Stop'
if ($DeepScan) { throw 'Use -Mode Full to clean ignored files within this checkout. Preview with -WhatIf.' }
if (-not (Get-Command python -CommandType Application -ErrorAction SilentlyContinue)) {
    throw 'Python 3.8 or newer is required for project cleanup.'
}

$project = Split-Path -Parent $PSScriptRoot
$arguments = @((Join-Path $project 'tool/clean_project.py'), '--mode', $Mode.ToLowerInvariant())
foreach ($path in $AdditionalPath) { $arguments += "--extra=$path" }
if (-not $PSCmdlet.ShouldProcess($project, "$Mode cleanup of selected repository files")) {
    $arguments += '--dry-run'
}

& python @arguments
if ($LASTEXITCODE -ne 0) { throw "Project cleanup exited with code $LASTEXITCODE." }
