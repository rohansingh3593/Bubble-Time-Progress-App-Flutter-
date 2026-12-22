param([switch]$Android, [switch]$Windows, [switch]$NativeVoice)
. "$PSScriptRoot/common.ps1"

$results = [ordered]@{}
function Run-Suite([string]$Name, [scriptblock]$Work) {
    try { & $Work; $results[$Name] = 'PASS' }
    catch {
        $results[$Name] = "FAILED OR BLOCKED: $($_.Exception.Message)"
        Write-Host "[$Name] $($results[$Name])"
    }
}
Run-Suite 'Fixture schema and relationships' {
    Invoke-Checked python @((Join-Path $Root 'scripts/validate_test_data.py'))
}
Run-Suite 'Hive materialization, reopen and seeded Flutter UI' {
    & "$PSScriptRoot/seed_test_data.ps1" -CheckOnly
}
Run-Suite 'Branch Flutter test suite' {
    Use-QaLock {
        Initialize-QaTools
        Assert-AppCheckout
        Initialize-QaFlutterPackages
        Invoke-Flutter (@('test','--no-pub','--reporter','expanded') + $Defines) "flutter-regressions-$(Get-Stamp).log"
    }
}
if ($NativeVoice) {
    Run-Suite 'Opt-in offline voice decoding' { & "$PSScriptRoot/run_native_voice_test.ps1" }
} else { $results['Opt-in offline voice decoding'] = 'NOT REQUESTED' }

if ($Android) { Run-Suite 'Android launch and evidence' { & "$PSScriptRoot/run_android.ps1" -Headless; & "$PSScriptRoot/run_android_functional.ps1" } }
else { $results['Android launch and evidence'] = 'NOT REQUESTED' }
if ($Windows) { Run-Suite 'Windows Sandbox launch and evidence' { & "$PSScriptRoot/run_windows.ps1" } }
else { $results['Windows Sandbox launch and evidence'] = 'NOT REQUESTED' }
$report = Join-Path $Root "reports/test-run-$(Get-Stamp).json"
Assert-QaPath $report
New-Item -ItemType Directory -Path (Split-Path -Parent $report) -Force | Out-Null
$results | ConvertTo-Json | Set-Content -LiteralPath $report -Encoding UTF8
Write-Host "QA suite report saved to $report"
$failed = @($results.GetEnumerator() | Where-Object { $_.Value -like 'FAILED OR BLOCKED:*' })
if ($failed.Count -gt 0) {
    $details = $failed | ForEach-Object { "$($_.Key) ($($_.Value))" }
    throw "[ERROR] $($details -join ' | ')"
}
