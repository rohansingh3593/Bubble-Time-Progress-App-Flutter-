param([string]$VoiceAssets = '', [switch]$SkipDependencies)
. "$PSScriptRoot/common.ps1"

Use-QaLock {
    Initialize-QaTools
    Assert-AppCheckout

    if (-not $VoiceAssets) { Initialize-QaVoiceModel }
    $dest = Join-Path $AppRoot 'assets/offline_voice'
    $manifest = Get-Content -LiteralPath (Join-Path $dest 'manifest.json') -Raw | ConvertFrom-Json
    foreach ($name in @('encoder.int8.onnx','decoder.int8.onnx','tokens.txt')) {
        $target = Join-Path $dest $name
        if (Test-Path -LiteralPath $target) { $asset = Get-Item -LiteralPath $target }
        else {
            if (-not $VoiceAssets -or -not (Test-Path -LiteralPath (Join-Path $VoiceAssets $name) -PathType Leaf)) {
                throw 'Offline voice assets are missing. Run python .\tool\prepare_voice_model.py from the repository root, or use -VoiceAssets.'
            }
            $asset = Get-Item -LiteralPath (Join-Path $VoiceAssets $name)
        }
        if ($asset.Length -ne $manifest.files.$name.bytes -or
            (Get-FileHash -LiteralPath $asset.FullName).Hash -ne $manifest.files.$name.sha256) {
            throw "Asset differs from the checksum pinned by the branch: $name"
        }
        if (-not (Test-Path -LiteralPath $target)) {
            Copy-Item -LiteralPath $asset.FullName -Destination $target
        }
    }

    if (-not $SkipDependencies) {
        Initialize-QaFlutterPackages -RefreshDependencies
    }
    if (-not (Test-Path -LiteralPath (Join-Path $FixtureRoot 'manifest.json'))) {
        Invoke-Checked python @((Join-Path $Root 'scripts/generate_test_data.py'))
    }
    Invoke-Checked python @((Join-Path $Root 'scripts/validate_test_data.py'))
    if (-not (Test-Path -LiteralPath (Join-Path $ReportsRoot 'original-before.json')) -and
        -not (Test-Path -LiteralPath (Join-Path $Root 'reports/original-before.json'))) {
        & (Join-Path $Root 'scripts/verify_isolation.ps1') -CaptureBaseline
    }
}
