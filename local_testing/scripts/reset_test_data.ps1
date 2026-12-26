param([ValidateSet('windows','android')][string]$Platform = 'windows')
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/android_common.ps1"

Use-QaLock {
    $source = if (Test-Path -LiteralPath (Get-BaselineFolder)) {
        Get-VerifiedBaseline
    } else {
        Initialize-QaTools
        Assert-AppCheckout
        Initialize-QaBaseline
    }
    if ($Platform -eq 'android') {
        Initialize-AndroidTools
        Set-AndroidDb $source -Replace
    } else { Set-WindowsDb $source -Replace }
    Write-Host "Reset $Platform to the verified baseline."
}
