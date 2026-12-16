param([switch]$RebuildBaseline, [switch]$CheckOnly, [switch]$Android)
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/android_common.ps1"

Use-QaLock {
    Initialize-QaTools
    Assert-Clone
    Invoke-Checked python @((Join-Path $Root 'scripts/validate_test_data.py'))
    Assert-QaPath $Baseline
    $fixtureHash = (Get-FileHash -LiteralPath (Join-Path $Root 'test_data/manifest.json')).Hash
    if ((Test-Path -LiteralPath $Baseline) -and -not $RebuildBaseline -and -not $CheckOnly) {
        $db = Get-VerifiedBaseline
        $meta = Get-Content -LiteralPath (Join-Path $Baseline 'baseline.json') -Raw | ConvertFrom-Json
        if ($meta.fixtureManifestSha256 -ne $fixtureHash) {
            throw 'Fixtures changed. Use -RebuildBaseline to prepare a new baseline without changing either runtime.'
        }
    } else {
        $stage = Join-Path $Root ("storage/.seed-" + [guid]::NewGuid().ToString('N'))
        Assert-QaPath $stage
        New-Item -ItemType Directory -Path $stage | Out-Null
        $env:MOMENTUM_QA_ROOT = $Root
        $env:MOMENTUM_QA_STAGE = $stage
        Invoke-Flutter (@('test','--no-pub','--reporter','expanded') + $Defines +
            @((Join-Path $Root 'scripts/seed_fixture_test.dart'))) "seed-$(Get-Stamp).log"
        if ((Get-FileHash -LiteralPath (Join-Path $Root 'test_data/manifest.json')).Hash -ne $fixtureHash) {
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
            commit = $Config.commit
            fixtureManifestSha256 = $fixtureHash
            databaseSha256 = (Get-FileHash -LiteralPath $candidate).Hash
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $stage 'baseline.json') -Encoding UTF8
        $old = $null
        if (Test-Path -LiteralPath $Baseline) {
            $old = Join-Path $Root "backups/baseline-$(Get-Stamp)"
            Assert-QaPath $old
            [IO.Directory]::Move($Baseline, $old)
        }
        try { [IO.Directory]::Move($stage, $Baseline) }
        catch {
            if ($old -and -not (Test-Path -LiteralPath $Baseline)) { [IO.Directory]::Move($old, $Baseline) }
            throw
        }
        $db = Get-VerifiedBaseline
        Copy-Item -LiteralPath (Join-Path $Baseline 'inventory.json') -Destination (Join-Path $Root 'reports/hive-inventory.json') -Force
    }
    if (-not (Test-Path -LiteralPath (Join-Path $WinState $HiveName))) {
        Set-WindowsDb $db
    }
    if ($Android) { Initialize-AndroidTools; Set-AndroidDb $db }
    Write-Host 'Verified baseline is ready. Android gets its own copy on first launch.'
}
