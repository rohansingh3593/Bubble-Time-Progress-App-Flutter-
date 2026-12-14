$ErrorActionPreference = 'Stop'
$global:LASTEXITCODE = 0
& (Join-Path $PSScriptRoot 'script/activate.ps1') @args
exit $LASTEXITCODE
