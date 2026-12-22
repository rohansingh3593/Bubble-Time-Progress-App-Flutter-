param([string]$Archive = '')
. "$PSScriptRoot/common.ps1"

Use-QaLock {
    Initialize-QaTools
    Assert-AppCheckout
    Initialize-QaFlutterPackages
    if ($Archive) {
        Initialize-QaVoiceModel
    } else {
        Initialize-QaVoiceModel -IncludeSample
        $Archive = Join-Path $AppRoot '.dart_tool/voice_model/whisper-base.tar.bz2'
        if (-not (Test-Path -LiteralPath $Archive -PathType Leaf)) {
            Invoke-Checked python @((Join-Path $AppRoot 'tool/prepare_voice_model.py'))
        }
    }
    Invoke-Checked python @((Join-Path $Root 'scripts/prepare_voice_sample.py'),$Archive)
    Invoke-Flutter (@('test','--no-pub','--reporter','expanded','--dart-define=RUN_NATIVE_VOICE_TEST=true') +
        $Defines + @('test/offline_voice_native_test.dart')) "native-voice-$(Get-Stamp).log"
}
