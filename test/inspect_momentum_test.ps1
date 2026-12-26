# Local command fakes only. No real device or Android SDK is used.
$ErrorActionPreference = 'Stop'
$inspect = Join-Path $PSScriptRoot '../script/Inspect-Momentum.ps1'
$previousExitCode = $global:LASTEXITCODE
$fixture = @{ full = $false; bad = $false; apk = $null; called = 0 }
function adb {
    $global:LASTEXITCODE = 0
    switch -Exact ($args -join ' ') {
        'devices -l' {
            'List of devices attached'
            'FAKE01 device product:fake transport_id:45'
            'FAKE02 device product:fake transport_id:46'
        }
        '-t 45 shell pm list users' { 'Users:'; '    UserInfo{0:HiddenName:12} running'; '    UserInfo{10:HiddenProfile:1}' }
        '-t 45 shell pm list packages -i --user 0 com.example.momentum' {
            'package:com.example.momentum  installer=com.android.vending'
            'package:com.example.momentumFake installer=null'
        }
        '-t 45 shell pm list packages -i --user 10 com.example.momentum' {
            'package:com.example.momentum.dev installer=null'
        }
        '-t 45 shell dumpsys package com.example.momentum' { 'versionCode=15 minSdk=24'; 'versionName=1.0.1' }
        '-t 45 shell dumpsys package com.example.momentum.dev' { 'versionCode=6'; 'versionName=1.0.0-dev' }
        '-t 45 shell pm path --user 0 com.example.momentum' { 'package:/data/app/~~abc=/release/base.apk' }
        '-t 45 shell pm path --user 10 com.example.momentum.dev' { 'package:/data/app/~~abc=/debug/base.apk' }
        default {
            if (!$fixture.full -or $args.Count -ne 5 -or $args[2] -ne 'pull' -or
                $args[3] -notmatch '^/data/app/~~abc=/(release|debug)/base.apk$') { throw 'Unexpected device operation.' }
            $fixture.called++
            $fixture.apk = $args[4]
            Set-Content -LiteralPath $fixture.apk -Value $args[3]
        }
    }
}
function aapt {
    $global:LASTEXITCODE = 0
    if ($args[0] -ne 'dump' -or $args[1] -ne 'badging') { throw 'Unexpected aapt invocation.' }
    if ((Get-Content -LiteralPath $args[2]) -match '/debug/') { "package: name='com.example.momentum.dev' versionCode='6'" }
    else { "package: name='com.example.momentum' versionCode='15'" }
}
function apksigner {
    $global:LASTEXITCODE = 0
    if ($args[0] -ne 'verify' -or $args[1] -ne '--print-certs') { throw 'Unexpected signer invocation.' }
    if ($fixture.bad) { $global:LASTEXITCODE = 1 }
    'Signer #1 certificate SHA-256 digest: ' + ('b' * 64)
}
function Assert-InventoryRejected([scriptblock]$Operation, [string]$Expected) {
    try { & $Operation | Out-Null } catch {
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
        return
    }
    throw 'Unsafe inventory unexpectedly succeeded.'
}
Assert-InventoryRejected { & $inspect } 'Select one authorized'
Assert-InventoryRejected { & $inspect -Serial missing } 'Select one authorized'
$rows = @(& $inspect -Serial FAKE01)
if ($rows.Count -ne 2 -or $rows[0].Installer -ne 'com.android.vending' -or $rows[0].VersionCode -ne '15' -or
    $rows[1].ProfileId -ne '10' -or $rows[1].Variant -ne 'Isolated' -or $rows[1].Installer -ne 'UNKNOWN' -or
    $fixture.called -ne 0 -or ($rows | ConvertTo-Json) -match 'Hidden|FAKE01') { throw 'Incorrect or private inventory.' }
$fixture.full = $true
$rows = @(& $inspect -Serial FAKE01 -ReadApkCertificate)
if ($rows[0].SignerSHA256 -cne ('B' * 64) -or $fixture.called -ne 2 -or
    (Test-Path -LiteralPath $fixture.apk)) { throw 'Signer verification or temporary cleanup failed.' }
$fixture.bad = $true
Assert-InventoryRejected { & $inspect -Serial FAKE01 -ReadApkCertificate } 'Inventory incomplete'
if (Test-Path -LiteralPath $fixture.apk) { throw 'Failed verification kept a local APK.' }
# The simulated signer failure must not fail the surrounding CI shell.
$global:LASTEXITCODE = $previousExitCode
Write-Output 'PASS device selection, redaction, variants, multiple profiles, signing and cleanup'
