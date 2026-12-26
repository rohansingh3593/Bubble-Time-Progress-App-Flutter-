param([Parameter(Mandatory)][string]$Backup, [ValidateSet('windows','android')][string]$Platform = 'windows')
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/android_common.ps1"

Use-QaLock {
    $source = Get-VerifiedBackup $Platform $Backup
    if ($Platform -eq 'android') {
        Initialize-AndroidTools
        Set-AndroidDb $source -Replace
    } else { Set-WindowsDb $source -Replace }
    Write-Host "Restored $Platform from $Backup. The previous database was backed up."
}
