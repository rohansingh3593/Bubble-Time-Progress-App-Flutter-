<#
.SYNOPSIS
Runs the Momentum Voice Assistant verification suite and writes case results.

.DESCRIPTION
Run the examples from the repository root. Checks Flutter and ADB, runs analysis and
the host Flutter tests, verifies the model files, and builds and inspects safe debug and
release APKs when prerequisites are present. With an authorized physical Android device
and installation approval, it runs Android integration checks. Live recording cases
require an operator. Reports and logs go under examine/voice_assistant/runs/<timestamp>.

.PARAMETER DeviceId
ADB serial of an authorized physical Android device. The runner selects the only eligible
device automatically when one is available. Emulators do not satisfy the device checks.

.PARAMETER LiveSpeech
Runs the native recording, lifecycle, silence, and repeated-command tests. Wait for the
operator prompts and speak the requested phrases.

.PARAMETER PrepareModel
Runs tool/prepare_voice_model.py to download and verify the offline speech model and
prepare the public sample used by the native decoder check.

.PARAMETER InstallApks
Offers to install the verified standalone debug and release APKs for manual verification.
The release APK can replace an existing com.example.momentum installation.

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
Replace YOUR_ADB_SERIAL with the physical device serial from adb devices -l.

.NOTES
Requires Flutter. Android checks use the SDK and ADB. Model preparation requires
Python 3. See examine/voice_assistant/DEVICE_VERIFICATION.md for the manual checklist.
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
$project = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$qa = Join-Path $project 'examine/voice_assistant'
$run = Join-Path $qa ('runs/' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
New-Item -ItemType Directory -Path $run -Force | Out-Null
$cases = Import-Csv -LiteralPath (Join-Path $qa 'TEST_CASES.csv') -Encoding UTF8
$byId = @{}
foreach ($case in $cases) { $byId[$case.Id] = $case }
$script:failed = $false
$script:blocked = $false
$script:deviceLabel = 'No physical device selected'
$debugPackageId = 'com.example.momentum.dev'
$releasePackageId = 'com.example.momentum'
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
        $line = $_.ToString()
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
    $testArguments = @('test', '--machine')
    if ($Arguments -notcontains '-d') {
        $testArguments += '--no-pub'
    }
    # Device tests regenerate debug plugin registration after a release build.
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

function Confirm-Deployment($Message) {
    Write-Host $Message
    if ($ApproveDeviceInstall) { return $true }
    if ($NonInteractive) { return $false }
    (Read-Host 'Type YES to authorize installation on this device') -ceq 'YES'
}

function Verify-Apk($Id, $Apk, $Build) {
    if ($Build.Exit -ne 0 -or -not (Test-Path -LiteralPath $Apk -PathType Leaf)) {
        Set-Result $Id 'FAIL' 'Build failed or did not produce the expected safe-flavor APK.' $Build.Log $Build.Time 'Windows host' "Build exit $($Build.Exit)"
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
    $null = Invoke-Logged 'flutter-doctor' $flutter @('doctor', '-v')
    $null = Invoke-Logged 'flutter-devices' $flutter @('devices')
    $serial = $null
    $adbLog = ''
    if ($adb) {
        $devices = Invoke-Logged 'adb-devices' $adb @('devices', '-l')
        $adbLog = $devices.Log
        if ($devices.Exit -eq 0) {
            $physical = @()
            foreach ($line in Get-Content -LiteralPath $devices.Log -Encoding UTF8) {
                if ($line -notmatch '^(\S+)\s+device(?:\s|$)') { continue }
                $candidate = $Matches[1]
                if ($candidate -like 'emulator-*') { continue }
                $qemu = & $adb -s $candidate shell getprop ro.kernel.qemu
                $bootQemu = & $adb -s $candidate shell getprop ro.boot.qemu
                $hardware = & $adb -s $candidate shell getprop ro.hardware
                $model = & $adb -s $candidate shell getprop ro.product.model
                if ($LASTEXITCODE -ne 0 -or $qemu -eq '1' -or $bootQemu -eq '1' -or
                    $hardware -match 'goldfish|ranchu|vbox|cutf' -or $model -match 'SDK built for|Android SDK|Emulator') { continue }
                $physical += $candidate
            }
            if ($DeviceId -and $physical -contains $DeviceId) { $serial = $DeviceId }
            if (-not $DeviceId -and $physical.Count -eq 1) { $serial = $physical[0] }
        }
    }
    if ($serial) {
        $model = (& $adb -s $serial shell getprop ro.product.model).Trim()
        $api = (& $adb -s $serial shell getprop ro.build.version.sdk).Trim()
        $script:deviceLabel = "$model (Android API $api)"
    } else {
        Write-Host 'No authorized physical Android device selected. Device checks are blocked.'
        foreach ($id in $androidIds + $installIds) {
            Set-Result $id 'BLOCKED' 'Select one authorized physical Android device. See ADB discovery log.' $adbLog '' $script:deviceLabel
        }
    }

    $dependencies = Invoke-Logged 'flutter-pub-get' $flutter @('pub', 'get')
    if ($dependencies.Exit -ne 0) { throw "Dependency resolution failed. See $($dependencies.Log)." }
    if ($PrepareModel) {
        $python = Get-Command python -ErrorAction SilentlyContinue
        if (-not $python) { throw 'Python is required with -PrepareModel.' }
        $prepared = Invoke-Logged 'prepare-voice-model' $python.Source @('tool/prepare_voice_model.py')
        if ($prepared.Exit -ne 0) { throw "Model preparation failed. See $($prepared.Log)." }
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
        Set-Result 'VA_HOST_004' 'BLOCKED' 'Verified model and bundled public sample are required. Use -PrepareModel.'
    }

    $verifiedApks = @{}
    foreach ($buildMode in @('debug', 'release')) {
        $id = if ($buildMode -eq 'debug') { 'VA_RELEASE_001' } else { 'VA_RELEASE_002' }
        if ($missingModel.Count -gt 0) {
            Set-Result $id 'BLOCKED' 'Prepare the verified offline model before building.' '' '' 'Windows host' ($missingModel -join ', ')
            continue
        }
        if (-not $sdk) {
            Set-Result $id 'BLOCKED' 'Android SDK could not be located.'
            continue
        }
        # Flutter filters dev plugins when generating the release registrant.
        $build = Invoke-Logged "apk-$buildMode" $flutter @('build', 'apk', '--flavor', 'safe', "--$buildMode")
        $apk = Join-Path $project "build/app/outputs/flutter-apk/app-safe-$buildMode.apk"
        if (Verify-Apk $id $apk $build) { $verifiedApks[$buildMode] = $apk }
    }

    if ($serial -and $missingModel.Count -gt 0) {
        foreach ($id in $androidIds) {
            Set-Result $id 'BLOCKED' 'Prepare the verified offline model before running integration tests.' '' '' $script:deviceLabel
        }
    } elseif ($serial) {
        $message = "Flutter integration tests install a debug test APK for $debugPackageId on $($script:deviceLabel). Use a dedicated test phone."
        if (Confirm-Deployment $message) {
            $deviceArgs = @('-d', $serial, '--flavor', 'safe')
            Run-FlutterTests 'android-task-flows' ($deviceArgs + 'integration_test/voice_assistant/voice_assistant_integration_test.dart') $null $androidIds[0..3] $script:deviceLabel
            if ($LiveSpeech) {
                Write-Host 'Unlock the phone, allow the microphone prompt, and follow each VA_OPERATOR cue.'
                Run-FlutterTests 'android-lifecycle' ($deviceArgs + 'integration_test/voice_assistant/voice_assistant_lifecycle_test.dart') $null @('VA_LIFECYCLE_001') $script:deviceLabel
                Run-FlutterTests 'android-live-speech' ($deviceArgs + 'integration_test/voice_assistant/voice_assistant_device_test.dart') $null @('VA_SPEECH_001', 'VA_SPEECH_002', 'VA_PERFORMANCE_001') $script:deviceLabel
            } else {
                foreach ($id in $androidIds[4..7]) {
                    Set-Result $id 'MANUAL VERIFICATION REQUIRED' 'Run with -LiveSpeech and a present operator.' '' '' $script:deviceLabel
                }
            }
            $null = Invoke-Logged 'android-test-logcat' $adb @('-s', $serial, 'logcat', '-d', '-t', '1200', '-v', 'threadtime',
                'flutter:V', 'AndroidRuntime:E', 'AudioRecord:W', '*:S')
        } else {
            foreach ($id in $androidIds) {
                Set-Result $id 'BLOCKED' 'Permission to install the integration APK was not provided.' '' '' $script:deviceLabel
            }
        }
    }
    if ($serial -and $InstallApks) {
        foreach ($buildMode in @('debug', 'release')) {
            $id = if ($buildMode -eq 'debug') { 'VA_RELEASE_003' } else { 'VA_RELEASE_004' }
            $packageId = if ($buildMode -eq 'debug') { $debugPackageId } else { $releasePackageId }
            if (-not $verifiedApks.ContainsKey($buildMode)) {
                Set-Result $id 'BLOCKED' "No verified $buildMode APK to install." '' '' $script:deviceLabel
                continue
            }
            if (-not (Confirm-Deployment "Install the standalone $buildMode APK on $($script:deviceLabel)?")) {
                Set-Result $id 'BLOCKED' 'Installation authorization was not provided.' '' '' $script:deviceLabel
                continue
            }
            $install = Invoke-Logged "install-$buildMode" $adb @('-s', $serial, 'install', '-r', $verifiedApks[$buildMode])
            if ($install.Exit -ne 0) {
                Record-Process $id $install '' "$buildMode APK installation failed." $script:deviceLabel
                continue
            }
            $package = Invoke-Logged "installed-$buildMode-permissions" $adb @('-s', $serial, 'shell', 'dumpsys', 'package', $packageId)
            if ($package.Exit -eq 0 -and (Select-String -LiteralPath $package.Log -SimpleMatch 'android.permission.RECORD_AUDIO' -Quiet)) {
                Set-Result $id 'MANUAL VERIFICATION REQUIRED' 'APK installed and reports RECORD_AUDIO. Launch Momentum and complete the standalone checklist before continuing.' $package.Log $install.Time $script:deviceLabel
                Write-Host "Check the $buildMode APK now using DEVICE_VERIFICATION.md."
                if (-not $NonInteractive) { $null = Read-Host 'Press Enter after recording the manual observations' }
                $null = Invoke-Logged "standalone-$buildMode-logcat" $adb @('-s', $serial, 'logcat', '-d', '-t', '1200',
                    '-v', 'threadtime', 'flutter:V', 'AndroidRuntime:E', 'AudioRecord:W', '*:S')
            } else {
                Set-Result $id 'FAIL' 'The installed package did not report RECORD_AUDIO.' $package.Log $install.Time $script:deviceLabel
            }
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
