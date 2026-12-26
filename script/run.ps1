<#
.SYNOPSIS
Runs Momentum's local Flutter development checks.

.DESCRIPTION
Run from the repository root. Validates Git whitespace and runs the Flutter tests.

.PARAMETER SkipFlutterTest
Skips the Flutter test suite.

.EXAMPLE
.\script\run.ps1
#>

[CmdletBinding()]
param([switch]$SkipFlutterTest)

$ErrorActionPreference = "Stop"
$failed = $false

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)] [string]$FilePath,
        [string[]]$Arguments = @()
    )

    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "'$FilePath $($Arguments -join ' ')' exited with code $LASTEXITCODE."
    }
}

function Invoke-Check {
    param(
        [Parameter(Mandatory = $true)] [string]$Label,
        [Parameter(Mandatory = $true)] [scriptblock]$Command
    )

    Write-Host "`n[run] $Label"

    try {
        & $Command
        Write-Host "[ok] $Label"
    }
    catch {
        Write-Host "[fail] $Label"
        Write-Host "   $($_.Exception.Message)"
        $script:failed = $true
    }
}

Push-Location (Split-Path -Parent $PSScriptRoot)
try {
    Invoke-Check -Label "git diff --check" -Command { Invoke-Native -FilePath git -Arguments @("diff", "--check") }

    if ($SkipFlutterTest) {
        Write-Host "`n[warn] flutter test"
        Write-Host "   Skipped by -SkipFlutterTest."
    }
    else {
        Invoke-Check -Label "flutter test" -Command { Invoke-Native -FilePath flutter -Arguments @("test") }
    }
}
finally {
    Pop-Location
}

if ($failed) {
    exit 1
}
