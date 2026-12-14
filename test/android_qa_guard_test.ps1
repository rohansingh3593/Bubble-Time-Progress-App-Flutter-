$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../script/VoiceAndroidQa.psm1') -Force
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('momentum-qa-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $root | Out-Null
$apk = Join-Path $root 'debug.apk'
Set-Content -LiteralPath $apk -Value 'synthetic APK fixture'
$driver = Join-Path $PSScriptRoot '../integration_test/voice_assistant/driver.dart'
$script:package = 'com.example.momentum.dev'
$script:transport = 4
$script:releasePresent = $true
$script:launched = 0
$script:replaceApkAfterInventory = $false

function Invoke-QaTestAapt {
    $global:LASTEXITCODE = 0
    "package: name='$script:package' versionCode='2'"
}

function Invoke-QaTestAdb {
    $global:LASTEXITCODE = 0
    switch ($args -join ' ') {
        'devices -l' { "emulator-5554 device product:sdk transport_id:$script:transport" }
        '-s emulator-5554 shell getprop ro.boot.qemu' { '1' }
        '-s emulator-5554 emu avd name' { ''; 'MomentumQa'; ''; 'OK' }
        '-s emulator-5554 shell pm list packages -f' {
            'package:/dev/base.apk=com.example.momentum.dev'
            if ($script:releasePresent) { 'package:/production/base.apk=com.example.momentum' }
        }
        '-s emulator-5554 shell dumpsys package com.example.momentum' {
            'versionCode=1'
            'lastUpdateTime=2026-12-14 09:00:00'
            if ($script:replaceApkAfterInventory) {
                Add-Content -LiteralPath $apk -Value 'different build'
                $script:replaceApkAfterInventory = $false
            }
        }
        default { throw "Unexpected ADB operation: $args" }
    }
}

function Assert-Rejected([scriptblock]$Operation, [string]$Message) {
    try { & $Operation } catch {
        if ($_.Exception.Message -notlike "*$Message*") { throw }
        return
    }
    throw "Expected rejection: $Message"
}

$adb = Get-Item function:Invoke-QaTestAdb | Select-Object -ExpandProperty ScriptBlock
$aapt = Get-Item function:Invoke-QaTestAapt | Select-Object -ExpandProperty ScriptBlock
$device = Get-VoiceEmulatorIdentity $adb 'emulator-5554'
$options = @{
    Adb = $adb; Aapt = $aapt; Device = $device; Apk = $apk
    Target = 'integration_test/qa.dart'; Driver = $driver
    Flutter = 'mock-flutter'; InventoryPrefix = Join-Path $root 'packages'
    InvokeLogged = {
        param($exe, $nativeArgs)
        $script:launched++
        if ($exe -cne 'mock-flutter' -or $nativeArgs[0] -cne 'drive' -or
            $nativeArgs -notcontains '--keep-app-running' -or $nativeArgs -notcontains '--use-application-binary' -or
            $nativeArgs -notcontains 'emulator-5554' -or $nativeArgs -notcontains $apk) {
            throw 'Unprotected Flutter command.'
        }
        [pscustomobject]@{ Exit = 0 }
    }
}

Assert-Rejected { Get-VoiceEmulatorIdentity $adb 'physical-phone' } 'explicit emulator'
Write-Output 'PASS physical device rejected'
$script:package = 'com.example.momentum'
Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'requires an APK'
if ($script:launched -ne 0) { throw 'Wrong APK reached Flutter.' }
Write-Output 'PASS release APK rejected before launch'
$script:package = 'com.example.momentum.dev'
$script:transport = 5
Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'emulator changed'
Write-Output 'PASS changed transport rejected'
$script:transport = 4
$result = Invoke-VerifiedVoiceAndroidOperation @options
if ($result.Exit -ne 0 -or $script:launched -ne 1) { throw 'Verified invocation was not run.' }
Write-Output 'PASS verified APK and cleanup disabled'

$script:replaceApkAfterInventory = $true
Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'APK changed before launch'
if ($script:launched -ne 1) { throw 'Changed APK reached Flutter.' }
Write-Output 'PASS changed APK rejected before launch'

$options.InvokeLogged = { throw 'Injected interruption' }
Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'Injected interruption'
$before = Get-Content -Raw -LiteralPath (Join-Path $root 'packages-before.txt')
$after = Get-Content -Raw -LiteralPath (Join-Path $root 'packages-after.txt')
if ($before -cne $after -or $after -notmatch 'com.example.momentum\b') {
    throw 'Post-check did not preserve the release package during interruption.'
}
Write-Output 'PASS interrupted invocation still verifies release inventory'

$options.InvokeLogged = {
    $script:releasePresent = $false
    [pscustomobject]@{ Exit = 1 }
}
Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'protected release package changed'
Write-Output 'PASS unexpected release package change fails closed'

