$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../script/VoiceAndroidQa.psm1') -Force
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('momentum-qa-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $root | Out-Null
$apk = Join-Path $root 'debug.apk'
Set-Content -LiteralPath $apk -Value 'synthetic APK fixture'
$driver = Join-Path $root 'driver.dart'
Set-Content -LiteralPath $driver -Value '// synthetic driver fixture'
$script:package = 'com.example.momentum.dev'
$script:transport = 4
$script:extraDevice = $false
$script:extraPackage = ''
$script:extraProfile = $false
$script:launched = 0
$script:replaceApkAfterInventory = $false

function Invoke-QaTestAapt {
    $global:LASTEXITCODE = 0
    "package: name='$script:package' versionCode='2'"
}

function Invoke-QaTestAdb {
    $global:LASTEXITCODE = 0
    switch ($args -join ' ') {
        'devices -l' {
            'List of devices attached'
            "emulator-5554 device product:sdk transport_id:$script:transport"
            if ($script:extraDevice) { 'physical-phone device transport_id:7' }
        }
        "-t $script:transport shell getprop ro.boot.qemu" { '1' }
        '-s emulator-5554 emu avd name' { ''; 'MomentumQa'; ''; 'OK' }
        '-t 4 shell pm list users' {
            'Users:'
            '    UserInfo{0:PrivateProfileName:123} running'
            if ($script:extraProfile) { '    UserInfo{10:Other:1}' }
        }
        '-t 4 shell pm list packages --user 0 com.example.momentum.dev' { 'package:com.example.momentum.dev' }
        '-t 4 shell pm list packages -u --user 0' {
            'package:com.example.momentum.dev'
            'package:unrelated.private'
            if ($script:extraPackage) { "package:$script:extraPackage" }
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
$script:extraDevice = $true
Assert-Rejected { Get-VoiceEmulatorIdentity $adb 'emulator-5554' } 'transport could not be verified'
$script:extraDevice = $false
Write-Output 'PASS physical and ambiguous devices rejected'
$script:package = 'com.example.momentum'
Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'requires an APK'
if ($script:launched -ne 0) { throw 'Wrong APK reached Flutter.' }
Write-Output 'PASS release APK rejected before launch'
$script:package = 'com.example.momentum.dev'
$script:transport = 5
Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'emulator changed'
Write-Output 'PASS changed transport rejected'
$script:transport = 4
$previousPlay = $env:MOMENTUM_PLAY_APPLICATION_ID
try {
    $env:MOMENTUM_PLAY_APPLICATION_ID = 'org.example.publicapp'
    foreach ($unsafeId in @('com.example.momentum', 'com.example.momentum.recovery', 'org.example.publicapp')) {
        $script:extraPackage = $unsafeId
        Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'Protected Momentum package'
    }
    $script:extraPackage = 'com.example.momentum.dev'
    Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'inventory could not be verified'
    $script:extraPackage = ''
    $script:extraProfile = $true
    Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'single verified profile'
    $script:extraProfile = $false
    $env:MOMENTUM_PLAY_APPLICATION_ID = 'com.example.momentum.dev'
    Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'colliding Play'
    if ($script:launched -ne 0) { throw 'Unsafe inventory reached a write.' }
} finally {
    $env:MOMENTUM_PLAY_APPLICATION_ID = $previousPlay
}
Write-Output 'PASS blocked legacy, recovery, Play, ambiguous and multi-profile environments'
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
if ($before -cne $after -or $after -notmatch 'Protected packages absent' -or
    $after -match 'emulator-5554|MomentumQa|unrelated.private|PrivateProfileName|transport_id') {
    throw 'Post-check did not preserve the release package during interruption.'
}
Write-Output 'PASS interrupted invocation still verifies release inventory'

$options.InvokeLogged = {
    $script:extraPackage = 'com.example.momentum'
    [pscustomobject]@{ Exit = 1 }
}
Assert-Rejected { Invoke-VerifiedVoiceAndroidOperation @options } 'Protected Momentum package'
Write-Output 'PASS unexpected release package change fails closed'
