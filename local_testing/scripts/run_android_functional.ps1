param([switch]$ExerciseCompletion)
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/android_common.ps1"

Use-QaLock {
    Initialize-AndroidTools
    Assert-AndroidOwnedApp
    $backup = $null
    if ($ExerciseCompletion) { $backup = Save-AndroidBackup }
    try {
        $arguments = @((Join-Path $Root 'scripts/android_ui_test.py'),$Adb,$Serial)
        if ($ExerciseCompletion) { $arguments += '--exercise-completion' }
        Invoke-Checked python $arguments
    } finally {
        if ($backup) {
            $source = Get-VerifiedBackup android (Split-Path -Leaf $backup)
            Set-AndroidDb $source -Replace
            Invoke-Adb @('shell','am','start','-W','-n',"$Package/$($Config.android.activity)")
        }
    }
}
