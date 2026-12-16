. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/android_common.ps1"

Use-QaLock {
    Initialize-AndroidTools
    Assert-AndroidOwnedApp
    Invoke-Adb @('shell','input','keyevent','KEYCODE_HOME') | Out-Null
    Start-Sleep -Seconds 2
    Invoke-Adb @('emu','kill')
}
