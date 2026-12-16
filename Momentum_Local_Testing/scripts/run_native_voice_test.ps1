param([string]$Archive = '')
. "$PSScriptRoot/common.ps1"

Use-QaLock {
    Initialize-QaTools
    Assert-AppCheckout
    if (-not $Archive) { $Archive = Join-Path $Config.original_repo '.dart_tool/voice_model/whisper-base.tar.bz2' }
    Invoke-Checked python @((Join-Path $Root 'scripts/prepare_voice_sample.py'),$Archive)
    Invoke-Flutter (@('test','--no-pub','--reporter','expanded','--dart-define=RUN_NATIVE_VOICE_TEST=true') +
        $Defines + @('test/offline_voice_native_test.dart')) "native-voice-$(Get-Stamp).log"
}
