param([switch]$RebuildBaseline, [switch]$CheckOnly, [switch]$Android)
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/android_common.ps1"

Use-QaLock {
    Initialize-QaTools
    Assert-AppCheckout
    Invoke-Checked python @((Join-Path $Root 'scripts/validate_test_data.py'))
    $current = Get-BaselineFolder
    $manifest = Join-Path $FixtureRoot 'manifest.json'
    Assert-QaPath $manifest
    $fixtureHash = (Get-FileHash -LiteralPath $manifest).Hash
    if ((Test-Path -LiteralPath $current) -and -not $RebuildBaseline -and -not $CheckOnly) {
        $db = Get-VerifiedBaseline
        $meta = Get-Content -LiteralPath (Join-Path $current 'baseline.json') -Raw | ConvertFrom-Json
        if ($meta.fixtureManifestSha256 -ne $fixtureHash) {
            throw 'Fixtures changed. Use -RebuildBaseline to prepare a new baseline without changing either runtime.'
        }
        if ($current -ne $Baseline) {
            [IO.Directory]::Move($current, $Baseline)
            $db = Get-VerifiedBaseline
        }
    } else {
        $stage = Join-Path $StorageRoot (".seed-" + [guid]::NewGuid().ToString('N'))
        Assert-QaPath $stage
        New-Item -ItemType Directory -Path $stage | Out-Null
        $env:MOMENTUM_QA_ARTIFACTS = $ArtifactRoot
        $env:MOMENTUM_QA_STAGE = $stage
        Invoke-Flutter (@('test','--no-pub','--reporter','expanded') + $Defines +
            @((Join-Path $Root 'scripts/seed_fixture_test.dart'))) "seed-$(Get-Stamp).log"
        if ((Get-FileHash -LiteralPath $manifest).Hash -ne $fixtureHash) {
            throw 'Fixtures changed during seeding. The staged database was not promoted.'
        }
        $candidate = Join-Path $stage $HiveName
        $inventory = Join-Path $stage 'inventory.json'
        Assert-QaPath $candidate
        Assert-QaPath $inventory
        if (-not (Test-Path -LiteralPath $inventory)) { throw 'Hive and widget verification did not finish.' }
        if ($CheckOnly) {
            Copy-Item -LiteralPath $inventory -Destination (Join-Path $Root "reports/hive-check-$(Get-Stamp).json")
            return
        }
        @{
            commit = $Config.fixture_id
            fixtureManifestSha256 = $fixtureHash
            databaseSha256 = (Get-FileHash -LiteralPath $candidate).Hash
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $stage 'baseline.json') -Encoding UTF8
        $old = $null
        if (Test-Path -LiteralPath $current) {
            $old = Join-Path $BackupRoot "baseline-$(Get-Stamp)"
            Assert-QaPath $old
            [IO.Directory]::Move($current, $old)
        }
        try { [IO.Directory]::Move($stage, $Baseline) }
        catch {
            if ($old -and -not (Test-Path -LiteralPath $current)) { [IO.Directory]::Move($old, $current) }
            throw
        }
        $db = Get-VerifiedBaseline
        Copy-Item -LiteralPath (Join-Path $Baseline 'inventory.json') -Destination (Join-Path $Root 'reports/hive-inventory.json') -Force
    }
    if (-not (Test-Path -LiteralPath (Join-Path $WinState $HiveName))) {
        Set-WindowsDb $db
    }
    if ($Android) { Initialize-AndroidTools; Set-AndroidDb $db }
    Write-Host "Verified baseline is ready in $Baseline."
}
