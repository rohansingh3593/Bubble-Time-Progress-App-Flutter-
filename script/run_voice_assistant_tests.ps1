<#
.SYNOPSIS
Runs the Momentum Voice Assistant verification suite and writes case results.

.DESCRIPTION
Run the examples from the repository root. Checks Flutter and ADB, runs analysis and
the host Flutter tests, verifies the model files, and inspects safe debug and upgrade
QA release APKs when prerequisites are present. Android integration checks require an
explicit disposable emulator and installation approval. Live recording cases
require an operator. Reports and logs go under examine/voice_assistant/runs/<timestamp>.

.PARAMETER DeviceId
Explicit ADB serial of a disposable Android emulator.

.PARAMETER LiveSpeech
Runs the native recording, lifecycle, silence, and repeated-command tests. Wait for the
operator prompts and speak the requested phrases.

.PARAMETER PrepareModel
Reruns tool/prepare_voice_model.py to verify and prepare the offline model and public
decoder sample. The runner also prepares these files automatically when missing.

.PARAMETER InstallApks
Offers to install the verified standalone debug APK on the selected emulator.

.PARAMETER ApproveDeviceInstall
Gives explicit advance approval for integration and requested standalone APK installations
on the selected device.

.PARAMETER NonInteractive
Skips install prompts and manual pauses. Installation is blocked unless
-ApproveDeviceInstall was supplied. A live speech run still needs an operator.

.EXAMPLE
.\script\run_voice_assistant_tests.ps1 -NonInteractive

.EXAMPLE
.\script\run_voice_assistant_tests.ps1 -NonInteractive -PrepareModel

.EXAMPLE
.\script\run_voice_assistant_tests.ps1 -DeviceId 'YOUR_ADB_SERIAL' -LiveSpeech -InstallApks

.EXAMPLE
.\script\run_voice_assistant_tests.ps1 -DeviceId 'YOUR_ADB_SERIAL' -NonInteractive -ApproveDeviceInstall
Use the serial of a disposable emulator from adb devices -l.

.NOTES
Requires Flutter. Android checks use the SDK and ADB. Model preparation requires
Python 3. The test case matrix describes the manual verification steps.
Exit 0 indicates no recorded automated failures or blockers. Exit 1 indicates an
automated failure or runner error. Exit 2 indicates blockers without failures.
#>

[CmdletBinding()]
param(
    [string]$DeviceId,
    [switch]$LiveSpeech,
    [switch]$PrepareModel,
    [switch]$InstallApks,
    [switch]$ApproveDeviceInstall,
    [switch]$NonInteractive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (($LiveSpeech -or $InstallApks) -and -not $DeviceId) {
    throw '-LiveSpeech and -InstallApks require an explicit emulator -DeviceId.'
}
Import-Module (Join-Path $PSScriptRoot 'VoiceAndroidQa.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'LaunchChecks.psm1') -Force
$project = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$qa = Join-Path $project 'examine/voice_assistant'
$run = Join-Path $qa ('runs/' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
New-Item -ItemType Directory -Path $run -Force | Out-Null
$cases = Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'voice_assistant_cases.csv') -Encoding UTF8
$byId = @{}
foreach ($case in $cases) { $byId[$case.Id] = $case }
$script:failed = $false
$script:blocked = $false
$script:deviceLabel = 'No disposable emulator selected'
$script:qaAvdName = ''
$debugPackageId = 'com.example.momentum.dev'
$upgradePackageId = 'com.example.momentum.upgrade'
$androidIds = @('VA_COMMAND_001', 'VA_COMMAND_002', 'VA_COMMAND_003', 'VA_COMMAND_004',
    'VA_LIFECYCLE_001', 'VA_SPEECH_001', 'VA_SPEECH_002', 'VA_PERFORMANCE_001')
$installIds = @('VA_RELEASE_003', 'VA_RELEASE_004')

function Set-Result($Id, $Status, $Actual, $Evidence = '', $Time = '', $Device = 'Windows host', $ErrorDetails = '') {
    $row = $byId[$Id]
    if (-not $row) { throw "Unknown test case $Id" }
    $row.Status = $Status
    $row.Actual = $Actual
    $row.Device = $Device
    $row.ExecutionTime = $Time
    $row.Evidence = if ($Evidence) { Split-Path -Leaf $Evidence } else { '' }
    $row.ErrorDetails = $ErrorDetails
    if ($Status -eq 'FAIL') { $script:failed = $true }
    if ($Status -eq 'BLOCKED') { $script:blocked = $true }
}

function Invoke-Logged($Name, $Executable, [string[]]$Arguments) {
    $log = Join-Path $run "$Name.log"
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Write-Host "Running $Name"
    # Native stderr is diagnostic output. The executable's exit code decides success.
    $ErrorActionPreference = 'Continue'
    & $Executable @Arguments 2>&1 | ForEach-Object {
        $line = $_.ToString() -replace 'emulator-[0-9]+', '[emulator]' -replace 'transport_id:[0-9]+', '[transport]'
        if ($script:qaAvdName) { $line = $line.Replace($script:qaAvdName, '[avd]') }
        Add-Content -LiteralPath $log -Value $line -Encoding UTF8
        if ($line -match 'VA_OPERATOR|VA_METRIC') { Write-Host $line }
    }
    $code = $LASTEXITCODE
    if ($null -eq $code) { throw "$Name did not return a process exit code." }
    Write-Host "$Name exit $code after $($watch.ElapsedMilliseconds) ms"
    [pscustomobject]@{ Exit = $code; Log = $log; Time = "$($watch.ElapsedMilliseconds) ms" }
}

function Record-Process($Id, $Result, $Success, $Failure, $Device = 'Windows host') {
    if ($Result.Exit -eq 0) {
        Set-Result $Id 'PASS' $Success $Result.Log $Result.Time $Device
    } else {
        Set-Result $Id 'FAIL' $Failure $Result.Log $Result.Time $Device "Exit $($Result.Exit). Review log."
    }
}

function Read-FlutterResults($Result) {
    $started = @{}
    $completed = @()
    foreach ($line in Get-Content -LiteralPath $Result.Log -Encoding UTF8) {
        if (-not $line.StartsWith('{')) { continue }
        $event = ConvertFrom-Json -InputObject $line
        switch ($event.type) {
            'testStart' { $started[$event.test.id] = @{ Name = $event.test.name; Time = $event.time } }
            'testDone' {
                if ($event.hidden -or -not $started.ContainsKey($event.testID)) { continue }
                $start = $started[$event.testID]
                $completed += [pscustomobject]@{
                    Name = $start.Name
                    Result = if ($event.skipped) { 'skipped' } else { $event.result }
                    Ms = $event.time - $start.Time
                }
            }
        }
    }
    $completed
}

function Run-FlutterTests($Name, [string[]]$Arguments, $GroupId, [string[]]$ExpectedIds = @(), $Device = 'Windows host') {
    if ($Arguments -contains '-d') { throw 'Device suites must use the verified APK driver.' }
    $testArguments = @('test', '--machine', '--no-pub')
    $result = Invoke-Logged $Name $flutter ($testArguments + $Arguments)
    $completed = @(Read-FlutterResults $result)
    $counts = @($completed | Group-Object Result | ForEach-Object { "$($_.Count) $($_.Name)" }) -join ', '
    if ($GroupId) {
        if ($result.Exit -eq 0 -and @($completed | Where-Object Result -eq 'success').Count -gt 0) {
            Set-Result $GroupId 'PASS' $counts $result.Log $result.Time $Device
        } else {
            Set-Result $GroupId 'FAIL' "Flutter test failed or produced no passing test results. $counts" $result.Log $result.Time $Device "Exit $($result.Exit). Review log."
        }
    }
    foreach ($id in $ExpectedIds) {
        $matching = @($completed | Where-Object { $_.Name -match ('(^|\s)' + [regex]::Escape($id) + '(\s|$)') })
        if ($matching.Count -eq 0) {
            Set-Result $id 'BLOCKED' 'No result for this test was emitted. Check runner or build failure.' $result.Log $result.Time $Device
        } elseif ($matching.Result -contains 'failure' -or $matching.Result -contains 'error') {
            Set-Result $id 'FAIL' 'A test assertion or runtime error failed. See test output.' $result.Log "$($matching[0].Ms) ms" $Device 'Test failure or error'
        } elseif ($matching.Result -contains 'skipped') {
            Set-Result $id 'NOT EXECUTED' 'The test runner reported a skip.' $result.Log $result.Time $Device
        } elseif (@($matching | Where-Object Result -eq 'success').Count -eq $matching.Count) {
            Set-Result $id 'PASS' 'The named test completed successfully.' $result.Log "$($matching[0].Ms) ms" $Device
        } else {
            Set-Result $id 'FAIL' 'Unexpected Flutter test result.' $result.Log $result.Time $Device
        }
    }
    if ($result.Exit -ne 0) { $script:failed = $true }
}

function Run-VoiceDeviceTests($Name, $Target, [string[]]$ExpectedIds) {
    $build = Invoke-Logged "$Name-build" $flutter @('build', 'apk', '--debug', '--flavor', 'safe', '--no-pub', '--target', $Target)
    $apk = Join-Path $project 'build/app/outputs/flutter-apk/app-safe-debug.apk'
    if ($build.Exit -ne 0 -or (Get-VoiceApkPackage $aapt $apk) -cne $debugPackageId) {
        throw "Could not verify the development APK for $Name."
    }
    $testApk = Join-Path $run "$Name.apk"
    Copy-Item -LiteralPath $apk -Destination $testApk
    $operation = @{
        Adb = $adb; Aapt = $aapt; Device = $device; Apk = $testApk
        Flutter = $flutter; Target = $Target
        Driver = Join-Path $project 'integration_test/voice_assistant/driver.dart'
        InventoryPrefix = Join-Path $run "$Name-packages"
        InvokeLogged = { param($exe, $nativeArgs) Invoke-Logged $Name $exe $nativeArgs }
    }
    $result = Invoke-VerifiedVoiceAndroidOperation @operation
    $passed = $result.Exit -eq 0 -and
        (Select-String -LiteralPath $result.Log -SimpleMatch 'All tests passed.' -Quiet)
    foreach ($id in $ExpectedIds) {
        if ($passed) {
            Set-Result $id 'PASS' 'The Android integration suite passed.' $result.Log $result.Time $script:deviceLabel
        } elseif (Select-String -LiteralPath $result.Log -Pattern ("Failure in method:.*\b" + [regex]::Escape($id) + "\b") -Quiet) {
            Set-Result $id 'FAIL' 'A named test failed. See driver output.' $result.Log $result.Time $script:deviceLabel
        } else {
            Set-Result $id 'BLOCKED' 'The failing suite did not confirm this case passed.' $result.Log $result.Time $script:deviceLabel
        }
    }
    if (-not $passed) { $script:failed = $true }
}

function Confirm-Deployment($Message) {
    Write-Host $Message
    if ($ApproveDeviceInstall) { return $true }
    if ($NonInteractive) { return $false }
    (Read-Host 'Type YES to authorize installation on this device') -ceq 'YES'
}

function Verify-Apk($Id, $Apk, $Build, $ExpectedPackage) {
    if ($Build.Exit -ne 0 -or -not (Test-Path -LiteralPath $Apk -PathType Leaf)) {
        Set-Result $Id 'FAIL' 'Build failed or did not produce the expected APK.' $Build.Log $Build.Time 'Windows host' "Build exit $($Build.Exit)"
        return $false
    }
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($Apk)
        try {
            foreach ($property in $manifest.files.PSObject.Properties) {
                $entry = $zip.GetEntry("assets/flutter_assets/assets/offline_voice/$($property.Name)")
                if ($null -eq $entry -or $entry.Length -ne $property.Value.bytes) {
                    throw "APK is missing or truncates $($property.Name)."
                }
            }
            $androidLibs = @($zip.Entries | Where-Object { $_.FullName -match '^lib/[^/]+/libsherpa-onnx-c-api\.so$' })
            if ($androidLibs.Count -eq 0) { throw 'APK contains no Sherpa ONNX C API library.' }
        } finally {
            $zip.Dispose()
        }
        if (-not $aapt) {
            Set-Result $Id 'BLOCKED' 'APK built, but AAPT is unavailable to verify the manifest.' $Build.Log $Build.Time
            return $false
        }
        if ((Get-VoiceApkPackage $aapt $Apk) -cne $ExpectedPackage) {
            throw "APK application ID did not match $ExpectedPackage."
        }
        $metadata = Invoke-Logged "$Id-permissions" $aapt @('dump', 'permissions', $Apk)
        if ($metadata.Exit -ne 0 -or -not (Select-String -LiteralPath $metadata.Log -SimpleMatch 'android.permission.RECORD_AUDIO' -Quiet)) {
            throw 'AAPT did not confirm the packaged RECORD_AUDIO permission.'
        }
        $hash = (Get-FileHash -LiteralPath $Apk -Algorithm SHA256).Hash
        Add-Content -LiteralPath $metadata.Log -Value "APK SHA256 $hash" -Encoding UTF8
        Set-Result $Id 'PASS' 'APK, manifest microphone permission, model files and native decoder library verified.' $metadata.Log $Build.Time
        return $true
    } catch {
        Set-Result $Id 'FAIL' $_.Exception.Message $Build.Log $Build.Time 'Windows host' $_.Exception.Message
        return $false
    }
}

Push-Location -LiteralPath $project
try {
    $flutter = (Get-Command flutter -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source)
    $adb = (Get-Command adb -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source)
    $sdk = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path $env:LOCALAPPDATA 'Android/Sdk')) |
        Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) } |
        Select-Object -First 1
    $aapt = $null
    if ($sdk) {
        $adbCandidate = Join-Path $sdk 'platform-tools/adb.exe'
        if (-not $adb -and (Test-Path -LiteralPath $adbCandidate)) { $adb = $adbCandidate }
        $aapt = Get-ChildItem -LiteralPath (Join-Path $sdk 'build-tools') -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'aapt.exe' } |
            Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    }
    if (-not $flutter) { throw 'Flutter is missing from PATH.' }
    $null = Invoke-Logged 'flutter-version' $flutter @('--version')
    $device = $null
    $adbLog = ''
    if ($adb) {
        $adbLog = (Invoke-Logged 'adb-version' $adb @('version')).Log
    }
    if ($DeviceId) {
        if (-not $adb -or -not $aapt) { throw 'Android QA requires ADB and AAPT.' }
        $device = Get-VoiceEmulatorIdentity $adb $DeviceId
        $script:qaAvdName = $device.Name
        $script:deviceLabel = 'Selected disposable Android emulator'
    } else {
        foreach ($id in $androidIds + $installIds) {
            Set-Result $id 'BLOCKED' 'Select an explicit disposable emulator for device checks.' $adbLog '' $script:deviceLabel
        }
    }

    $dependencies = Invoke-Logged 'flutter-pub-get' $flutter @('pub', 'get')
    if ($dependencies.Exit -ne 0) { throw "Dependency resolution failed. See $($dependencies.Log)." }
    $modelPreparationLog = ''
    if ($PrepareModel) {
        $python = Get-Command python -ErrorAction SilentlyContinue
        if (-not $python) { throw 'Python is required with -PrepareModel.' }
        $prepared = Invoke-Logged 'prepare-voice-model' $python.Source @('tool/prepare_voice_model.py')
        if ($prepared.Exit -ne 0) { throw "Model preparation failed. See $($prepared.Log)." }
    }
    else {
        try {
            Initialize-MomentumVoiceModel -ProjectRoot $project -IncludeSample
        }
        catch {
            $modelPreparationLog = Join-Path $run 'prepare-voice-model.log'
            Set-Content -LiteralPath $modelPreparationLog -Value $_.Exception.Message -Encoding UTF8
            Write-Warning $_.Exception.Message
        }
    }
    $manifestPath = 'assets/offline_voice/manifest.json'
    $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
    $missingModel = @(foreach ($property in $manifest.files.PSObject.Properties) {
        $file = Join-Path 'assets/offline_voice' $property.Name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
            (Get-Item -LiteralPath $file).Length -ne $property.Value.bytes -or
            (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $property.Value.sha256) { $file }
    })

    $analysis = Invoke-Logged 'flutter-analyze' $flutter @('analyze', '--no-pub')
    Record-Process 'VA_HOST_005' $analysis 'Flutter analysis succeeded.' 'Flutter analysis exited nonzero. Independent tests will still run.'
    Run-FlutterTests 'voice-unit' @('test/voice_tasks_test.dart', 'test/voice_natural_language_test.dart',
        'test/voice_recording_level_test.dart', 'test/voice_assistant/incomplete_command_test.dart') 'VA_HOST_001' @('VA_COMMAND_006')
    Run-FlutterTests 'voice-widget' @('test/voice_assistant/voice_assistant_state_test.dart', 'test/voice_tasks_widget_test.dart',
        'test/task_form_test.dart') 'VA_HOST_002' @('VA_INIT_002', 'VA_INIT_003', 'VA_LIFECYCLE_002', 'VA_SPEECH_003')
    Run-FlutterTests 'flutter-full-suite' @() 'VA_HOST_003'
    if ($missingModel.Count -eq 0 -and (Test-Path -LiteralPath '.dart_tool/voice_model/sample.pcm')) {
        Run-FlutterTests 'native-decoder' @('--dart-define=RUN_NATIVE_VOICE_TEST=true',
            'test/offline_voice_native_test.dart') 'VA_HOST_004'
    } else {
        Set-Result 'VA_HOST_004' 'BLOCKED' 'Verified model and bundled public sample are required. Review model preparation and rerun with -PrepareModel.' $modelPreparationLog
    }

    $verifiedApks = @{}
    foreach ($buildMode in @('debug', 'release')) {
        $id = if ($buildMode -eq 'debug') { 'VA_RELEASE_001' } else { 'VA_RELEASE_002' }
        if ($missingModel.Count -gt 0) {
            Set-Result $id 'BLOCKED' 'Prepare the verified offline model before building.' $modelPreparationLog '' 'Windows host' ($missingModel -join ', ')
            continue
        }
        if (-not $sdk) {
            Set-Result $id 'BLOCKED' 'Android SDK could not be located.'
            continue
        }
        if ($buildMode -eq 'release' -and
            (-not $env:MOMENTUM_UPGRADE_KEYSTORE_PATH -or -not $env:MOMENTUM_UPGRADE_KEYSTORE_PASSWORD -or
                -not $env:MOMENTUM_UPGRADE_KEY_ALIAS -or -not $env:MOMENTUM_UPGRADE_KEY_PASSWORD)) {
            Set-Result $id 'BLOCKED' 'Disposable signing inputs for the upgrade QA flavor are unavailable.'
            continue
        }
        # Flutter filters dev plugins when generating the release registrant.
        $flavor = if ($buildMode -eq 'debug') { 'safe' } else { 'upgrade' }
        $build = Invoke-Logged "apk-$buildMode" $flutter @('build', 'apk', '--flavor', $flavor, "--$buildMode")
        $apk = Join-Path $project "build/app/outputs/flutter-apk/app-$flavor-$buildMode.apk"
        $expectedPackage = if ($buildMode -eq 'debug') { $debugPackageId } else { $upgradePackageId }
        if ((Verify-Apk $id $apk $build $expectedPackage) -and $buildMode -eq 'debug') {
            $verifiedApks.debug = Join-Path $run 'standalone-safe-debug.apk'
            Copy-Item -LiteralPath $apk -Destination $verifiedApks.debug
        }
    }

    if ($device -and $missingModel.Count -gt 0) {
        foreach ($id in $androidIds) {
            Set-Result $id 'BLOCKED' 'Prepare the verified offline model before running integration tests.' $modelPreparationLog '' $script:deviceLabel
        }
    } elseif ($device) {
        if (Confirm-Deployment "Run the verified development APK on $($script:deviceLabel)?") {
            Run-VoiceDeviceTests 'android-task-flows' 'integration_test/voice_assistant/voice_assistant_integration_test.dart' $androidIds[0..3]
            if ($LiveSpeech) {
                Write-Host 'Allow the microphone prompt and follow each VA_OPERATOR cue.'
                Run-VoiceDeviceTests 'android-lifecycle' 'integration_test/voice_assistant/voice_assistant_lifecycle_test.dart' @('VA_LIFECYCLE_001')
                Run-VoiceDeviceTests 'android-live-speech' 'integration_test/voice_assistant/voice_assistant_device_test.dart' @('VA_SPEECH_001', 'VA_SPEECH_002', 'VA_PERFORMANCE_001')
            } else {
                foreach ($id in $androidIds[4..7]) {
                    Set-Result $id 'MANUAL VERIFICATION REQUIRED' 'Run with -LiveSpeech and a present operator.' '' '' $script:deviceLabel
                }
            }
        } else {
            foreach ($id in $androidIds) {
                Set-Result $id 'BLOCKED' 'Permission to install the integration APK was not provided.' '' '' $script:deviceLabel
            }
        }
    }
    if ($device -and $InstallApks) {
        Set-Result 'VA_RELEASE_004' 'MANUAL VERIFICATION REQUIRED' 'Verify release installs using the separate signed release workflow.' '' '' $script:deviceLabel
        if ($verifiedApks.ContainsKey('debug') -and (Confirm-Deployment "Install the verified standalone debug APK on $($script:deviceLabel)?")) {
            $operation = @{
                Adb = $adb; Aapt = $aapt; Device = $device; Apk = $verifiedApks.debug
                InventoryPrefix = Join-Path $run 'standalone-debug-packages'
                InvokeLogged = { param($exe, $nativeArgs) Invoke-Logged 'install-standalone-debug' $exe $nativeArgs }
            }
            $install = Invoke-VerifiedVoiceAndroidOperation @operation
            if ($install.Exit -eq 0) {
                Set-Result 'VA_RELEASE_003' 'MANUAL VERIFICATION REQUIRED' 'Verified debug APK installed. Complete the standalone checklist.' $install.Log $install.Time $script:deviceLabel
            } else {
                Record-Process 'VA_RELEASE_003' $install '' 'Debug APK installation failed.' $script:deviceLabel
            }
        } else {
            Set-Result 'VA_RELEASE_003' 'BLOCKED' 'A verified debug APK and installation approval are required.' '' '' $script:deviceLabel
        }
    }
} catch {
    $script:failed = $true
    $failure = $_.Exception.Message
    Write-Host "Critical failure: $failure"
    Set-Content -LiteralPath (Join-Path $run 'runner-error.log') -Value $failure -Encoding UTF8
} finally {
    Pop-Location
    $cases | Export-Csv -LiteralPath (Join-Path $run 'case-results.csv') -NoTypeInformation -Encoding UTF8
    $summary = @("Voice Assistant verification | $(Get-Date -Format o)", "Cases: $($cases.Count)")
    foreach ($status in @('PASS', 'FAIL', 'BLOCKED', 'MANUAL VERIFICATION REQUIRED', 'NOT EXECUTED')) {
        $count = @($cases | Where-Object Status -eq $status).Count
        $summary += "$status - $count"
    }
    $summary += "Details: $run"
    $summary | Set-Content -LiteralPath (Join-Path $run 'summary.txt') -Encoding UTF8
    $summary | Write-Host
}
if ($script:failed) { exit 1 }
if ($script:blocked) { exit 2 }
exit 0
