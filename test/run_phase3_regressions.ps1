[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
    & (Join-Path $PSScriptRoot 'android_qa_guard_test.ps1')
    $flutter = Get-Command flutter -CommandType Application -ErrorAction Stop | Select-Object -First 1
    & $flutter.Source test --no-pub test/hive_upgrade_regression_test.dart test/task_foundation_test.dart test/local_web_server_test.dart
    if ($LASTEXITCODE -ne 0) { throw 'Flutter storage and Local Web regressions failed.' }
} finally {
    Pop-Location
}
