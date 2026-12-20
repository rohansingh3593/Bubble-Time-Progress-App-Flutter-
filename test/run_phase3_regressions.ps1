[CmdletBinding()]
param([string]$Python = 'python')

$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
    & (Join-Path $PSScriptRoot 'android_qa_guard_test.ps1')
    flutter test --no-pub test/hive_upgrade_regression_test.dart test/task_foundation_test.dart test/cloud_sync_test.dart
    if ($LASTEXITCODE -ne 0) { throw 'Flutter storage and sync regressions failed.' }
    & $Python -m pytest -q -p no:cacheprovider backend/test_sync.py
    if ($LASTEXITCODE -ne 0) { throw 'Backend sync regressions failed.' }
} finally {
    Pop-Location
}
