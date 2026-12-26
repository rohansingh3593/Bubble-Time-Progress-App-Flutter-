param([switch]$Rebuild, [switch]$Headless, [switch]$CaptureOnly, [switch]$LocalWeb)
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/android_common.ps1"

Use-QaLock {
    Initialize-AndroidTools
    Assert-AppCheckout
    if ($CaptureOnly) { Save-AndroidEvidence; return }
    $baseline = Initialize-QaBaseline
    $apk = Get-QaApk -Rebuild:$Rebuild
    Start-QaAvd -ShowEmulator:(-not $Headless)
    Register-QaAndroidApp $apk -Reinstall:$Rebuild
    Set-AndroidDb $baseline
    Assert-AndroidOwnedApp
    Invoke-Adb @('shell','am','start','-W','-n',"$Package/$($Config.android.activity)")
    Start-Sleep -Seconds 3
    Save-AndroidEvidence
}

if ($LocalWeb) {
    & (Join-Path $AppRoot 'script/local_web_emulator.ps1') -Watch -Serial $Serial
}
