param([switch]$RebuildBaseline, [switch]$CheckOnly, [switch]$Android)
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/android_common.ps1"

Use-QaLock {
    Initialize-QaTools
    Assert-AppCheckout
    $current = Get-BaselineFolder
    if ((Test-Path -LiteralPath $current) -and -not $RebuildBaseline -and -not $CheckOnly) {
        Invoke-Checked python @((Join-Path $Root 'scripts/validate_test_data.py'))
        $db = Get-VerifiedBaseline
        $manifest = Join-Path $FixtureRoot 'manifest.json'
        Assert-QaPath $manifest
        $meta = Get-Content -LiteralPath (Join-Path $current 'baseline.json') -Raw | ConvertFrom-Json
        if ($meta.fixtureManifestSha256 -ne (Get-FileHash -LiteralPath $manifest).Hash) {
            throw 'Fixtures changed. Run seed_test_data.ps1 -RebuildBaseline to prepare a new baseline.'
        }
        if ($current -ne $Baseline) {
            [IO.Directory]::Move($current, $Baseline)
            $db = Get-VerifiedBaseline
        }
    } else {
        $db = Initialize-QaBaseline -RebuildBaseline:$RebuildBaseline -CheckOnly:$CheckOnly
    }
    if ($CheckOnly) { return }
    if (-not (Test-Path -LiteralPath (Join-Path $WinState $HiveName))) {
        Set-WindowsDb $db
    }
    if ($Android) { Initialize-AndroidTools; Set-AndroidDb $db }
    Write-Host "Verified baseline is ready in $Baseline."
}
