param([string]$VoiceAssets = '', [switch]$SkipDependencies)
. "$PSScriptRoot/common.ps1"

Use-QaLock {
    Initialize-QaTools
    if (-not (Test-Path -LiteralPath $Clone)) {
        Assert-QaPath $Clone
        $pinnedObject = $Config.commit + '^{commit}'
        try { Invoke-Checked git @('-C',$Config.original_repo,'cat-file','-e',$pinnedObject) }
        catch { throw "The app checkout does not contain the pinned QA commit $($Config.commit). Fetch the branch history before running setup." }
        Invoke-Checked git @('-c','core.hooksPath=NUL','clone','--no-local','--no-checkout','--single-branch',
            '--branch',$Config.branch,$Config.original_repo,$Clone)
        Invoke-Checked git @('-C',$Clone,'switch','-C',$Config.branch,$Config.commit)
        Invoke-Checked git @('-C',$Clone,'remote','remove','origin')
    }
    Assert-Clone

    if (-not $VoiceAssets) { $VoiceAssets = Join-Path $Config.original_repo 'assets/offline_voice' }
    $dest = Join-Path $Clone 'assets/offline_voice'
    Assert-QaPath $dest
    $manifest = Get-Content -LiteralPath (Join-Path $dest 'manifest.json') -Raw | ConvertFrom-Json
    foreach ($name in @('encoder.int8.onnx','decoder.int8.onnx','tokens.txt')) {
        $target = Join-Path $dest $name
        Assert-QaPath $target
        if (Test-Path -LiteralPath $target) { $asset = Get-Item -LiteralPath $target }
        else {
            $source = Join-Path $VoiceAssets $name
            if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
                throw 'Offline voice assets are missing. Run python .\workspace\momentum\tool\prepare_voice_model.py from the QA folder, then rerun setup, or use -VoiceAssets.'
            }
            $asset = Get-Item -LiteralPath $source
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
        Invoke-Flutter @('pub','get','--offline') "pub-get-$(Get-Stamp).log"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Root 'test_data/manifest.json'))) {
        Invoke-Checked python @((Join-Path $Root 'scripts/generate_test_data.py'))
    }
    Invoke-Checked python @((Join-Path $Root 'scripts/validate_test_data.py'))
    if (-not (Test-Path -LiteralPath (Join-Path $Root 'reports/original-before.json'))) {
        & (Join-Path $Root 'scripts/verify_isolation.ps1') -CaptureBaseline
    }
}
