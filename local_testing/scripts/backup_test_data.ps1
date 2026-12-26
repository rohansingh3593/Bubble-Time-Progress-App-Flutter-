param([ValidateSet('windows','android')][string]$Platform = 'windows')
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/android_common.ps1"

Use-QaLock {
    if ($Platform -eq 'android') {
        Initialize-AndroidTools
        Save-AndroidBackup
    } else {
        Assert-WindowsClosed
        Save-RuntimeBackup windows (Join-Path $WinState $HiveName)
    }
}
