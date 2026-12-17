<#
.SYNOPSIS
Runs all Momentum test suites and reports failures and blocked prerequisites.

.DESCRIPTION
Run from the repository root. Runs backend checks and API smoke tests, the complete
Flutter host suite and native voice decoder, Android integration and APK verification,
the reference screenshot test matrix, and the iOS and macOS XCTest targets.

Existing runners perform the actual tests. Android device checks require an
explicit disposable emulator. Use -LiveSpeech to enable operator prompts and complete any
standalone APK observations requested by the voice runner. Apple tests require
Xcode. Results and individual suite logs are written under build/test-runs/.

.PARAMETER DeviceId
Explicit ADB serial of a disposable emulator, such as emulator-5554.

.PARAMETER LiveSpeech
Enables Android microphone and live speech cases. Requires a selected emulator
and an operator.

.PARAMETER NonInteractive
Runs without asking for Android deployment approval. Deployments need
-ApproveDeviceInstall in this mode. Live speech still requires an operator.

.PARAMETER ApproveDeviceInstall
Authorizes the Android test and standalone APK installations on the selected device.

.PARAMETER MongoUrl
MongoDB URI for the backend smoke test. Defaults to mongodb://127.0.0.1:27017.

.PARAMETER MongoDatabase
Dedicated test database for task CRUD. Defaults to momentum_all_tests.

.PARAMETER ApiPort
Loopback port for the temporary API smoke-test server. Defaults to 18000.

.PARAMETER FontDirectory
TTF directory for screenshot tests. The default uses the Momentum font cache or
the Windows Fonts folder.

.PARAMETER IosDestination
Xcode iOS test destination, for example platform=iOS Simulator,id=YOUR_SIMULATOR_UDID.
Provide this on a Mac to select the iOS simulator or test device.

.EXAMPLE
.\script\run_all_tests.ps1

.EXAMPLE
.\script\run_all_tests.ps1 -DeviceId 'YOUR_ADB_SERIAL'

.EXAMPLE
.\script\run_all_tests.ps1 -NonInteractive -MongoDatabase momentum_all_tests

.EXAMPLE
.\script\run_all_tests.ps1 -FontDirectory 'C:\MomentumFonts' -ApiPort 18001

.NOTES
The script prepares the pinned offline model and its sample if files are
missing and Python is available. The screenshot runner captures every palette
and both themes when it has the fonts. Its report records rendering exceptions.

Exit 0 means the suites ran successfully. Exit 1 means at least one suite failed.
Exit 2 means at least one prerequisite blocked a suite and no suite failed.
#>

[CmdletBinding()]
param(
    [string]$DeviceId,
    [switch]$LiveSpeech,
    [switch]$NonInteractive,
    [switch]$ApproveDeviceInstall,
    [string]$MongoUrl = 'mongodb://127.0.0.1:27017',
    [string]$MongoDatabase = 'momentum_all_tests',
    [ValidateRange(1, 65535)][int]$ApiPort = 18000,
    [string]$FontDirectory,
    [string]$IosDestination
)

$ErrorActionPreference = 'Stop'
if ($LiveSpeech -and -not $DeviceId) { throw '-LiveSpeech requires an explicit emulator -DeviceId.' }
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$runDirectory = Join-Path $projectRoot ('build/test-runs/' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
New-Item -ItemType Directory -Path $runDirectory -Force | Out-Null
$powerShell = (Get-Process -Id $PID).Path
$launcherArguments = @('-NoLogo', '-NoProfile', '-File')
$results = [System.Collections.Generic.List[object]]::new()
$python = Get-Command python, python3, py -ErrorAction SilentlyContinue
$flutter = Get-Command flutter -ErrorAction SilentlyContinue
$isWindowsHost = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT

function Record-Suite {
    param([string]$Name, [string]$Status, [string]$Detail, [string]$Log = '')

    $results.Add([pscustomobject]@{ Suite = $Name; Status = $Status; Detail = $Detail; Log = $Log })
    Write-Host "[$Status] $Name - $Detail"
}

function Invoke-TestSuite {
    param(
        [string]$Name,
        [string]$Executable,
        [string[]]$Arguments,
        [int[]]$BlockedExitCodes = @()
    )

    $log = Join-Path $runDirectory ("$Name.log")
    Write-Host "Running $Name"
    try {
        $ErrorActionPreference = 'Continue'
        & $Executable @Arguments 2>&1 | ForEach-Object { $_.ToString() } |
            Tee-Object -FilePath $log | Out-Host
        $code = $LASTEXITCODE
    }
    catch {
        Record-Suite $Name 'FAIL' $_.Exception.Message $log
        return
    }

    if ($code -eq 0) {
        Record-Suite $Name 'PASS' 'Completed successfully.' $log
    }
    elseif ($code -in $BlockedExitCodes) {
        Record-Suite $Name 'BLOCKED' "Child runner reported blocked cases (exit $code)." $log
    }
    else {
        Record-Suite $Name 'FAIL' "Exited with code $code." $log
    }
}

function Test-LocalPort {
    param([int]$Port)

    $connection = [Net.Sockets.TcpClient]::new()
    try {
        $attempt = $connection.ConnectAsync('127.0.0.1', $Port)
        return ($attempt.Wait(750) -and $connection.Connected)
    }
    catch {
        return $false
    }
    finally {
        $connection.Dispose()
    }
}

Push-Location -LiteralPath $projectRoot
try {
    if (-not $python -or -not (Get-Command git -ErrorAction SilentlyContinue)) {
        Record-Suite 'backend-source' 'BLOCKED' 'Python 3 and Git are required.'
    }
    else {
        $arguments = $launcherArguments + @((Join-Path $PSScriptRoot 'run.ps1'), '-SkipDependencyInstall', '-SkipFlutterTest')
        Invoke-TestSuite 'backend-source' $powerShell $arguments
    }

    if (-not $isWindowsHost -or -not $python) {
        Record-Suite 'backend-api' 'BLOCKED' 'The API smoke-test script requires Windows and Python 3.'
    }
    elseif ($MongoUrl -eq 'mongodb://127.0.0.1:27017' -and -not (Test-LocalPort 27017)) {
        Record-Suite 'backend-api' 'BLOCKED' 'No MongoDB listener on 127.0.0.1:27017. Start MongoDB or pass -MongoUrl.'
    }
    elseif (Test-LocalPort $ApiPort) {
        Record-Suite 'backend-api' 'BLOCKED' "The temporary API port $ApiPort is in use. Choose another -ApiPort."
    }
    else {
        $arguments = $launcherArguments + @((Join-Path $PSScriptRoot 'api_test.ps1'),
            '-VenvName', '.venv_backend', '-HostAddress', '127.0.0.1', '-Port', "$ApiPort",
            '-MongoUrl', $MongoUrl, '-MongoDatabase', $MongoDatabase, '-NoKeepAlive')
        Invoke-TestSuite 'backend-api' $powerShell $arguments
    }

    if ($isWindowsHost) {
        $arguments = $launcherArguments + @((Join-Path $projectRoot 'test/android_qa_guard_test.ps1'))
        Invoke-TestSuite 'android-package-guard' $powerShell $arguments
        $arguments = $launcherArguments + @((Join-Path $projectRoot 'test/script_cleanup_test.ps1'))
        Invoke-TestSuite 'build-cleanup-guard' $powerShell $arguments
        $arguments = $launcherArguments + @((Join-Path $projectRoot 'test/launch_reliability_test.ps1'))
        Invoke-TestSuite 'launch-reliability' $powerShell $arguments
    }

    $backendPython = if ($isWindowsHost) { '.venv_backend/Scripts/python.exe' }
        else { '/tmp/momentum_backend_venv/bin/python' }
    if (Test-Path -LiteralPath $backendPython -PathType Leaf) {
        Invoke-TestSuite 'backend-sync' (Resolve-Path -LiteralPath $backendPython).Path @('-m', 'unittest', 'discover', '-s', 'backend', '-v')
    }
    else {
        Record-Suite 'backend-sync' 'BLOCKED' 'Run script/run.ps1 to prepare the backend environment.'
    }

    if (-not $flutter) {
        Record-Suite 'flutter-and-android' 'BLOCKED' 'Flutter must be on PATH.'
    } else {
        $modelPaths = @('assets/offline_voice/encoder.int8.onnx', 'assets/offline_voice/decoder.int8.onnx',
            'assets/offline_voice/tokens.txt', '.dart_tool/voice_model/sample.pcm')
        $missingModel = @($modelPaths | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
        if ($missingModel.Count -gt 0) {
            $modelPython = Get-Command python, python3 -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($modelPython) {
                Invoke-TestSuite 'voice-model-prepare' $modelPython.Source @('tool/prepare_voice_model.py')
            }
            else {
                Record-Suite 'voice-model-prepare' 'BLOCKED' 'Python is required to prepare the missing model files or sample.'
            }
        }

        if ($isWindowsHost) {
            $arguments = $launcherArguments + @((Join-Path $PSScriptRoot 'run_voice_assistant_tests.ps1'))
            if ($DeviceId) { $arguments += @('-DeviceId', $DeviceId, '-InstallApks') }
            if ($LiveSpeech) { $arguments += '-LiveSpeech' }
            if ($NonInteractive) { $arguments += '-NonInteractive' }
            if ($ApproveDeviceInstall) { $arguments += '-ApproveDeviceInstall' }

            Invoke-TestSuite 'flutter-and-android' $powerShell $arguments -BlockedExitCodes @(2)
        }
        else {
            Invoke-TestSuite 'flutter-analysis' $flutter.Source @('analyze')
            Invoke-TestSuite 'flutter-tests' $flutter.Source @('test', 'test')
            $missingModel = @($modelPaths | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
            if ($missingModel.Count -eq 0) {
                Invoke-TestSuite 'offline-voice-decoder' $flutter.Source @('test', '--dart-define=RUN_NATIVE_VOICE_TEST=true', 'test/offline_voice_native_test.dart')
            }
            else {
                Record-Suite 'offline-voice-decoder' 'BLOCKED' 'The offline model or public sample is missing.'
            }
            Record-Suite 'android-verification' 'BLOCKED' 'The Android device and APK audit runner requires Windows.'
        }
    }

    if (-not $flutter -or -not (Get-Command python -ErrorAction SilentlyContinue)) {
        Record-Suite 'screenshot-reference' 'BLOCKED' 'Flutter and Python are required.'
    }
    else {
        $arguments = $launcherArguments + @((Join-Path $PSScriptRoot 'capture_screenshots.ps1'),
            '-Palette', 'all', '-Theme', 'both',
            '-OutputDirectory', (Join-Path $runDirectory 'screenshots'))
        if ($PSBoundParameters.ContainsKey('FontDirectory')) { $arguments += @('-FontDirectory', $FontDirectory) }
        Invoke-TestSuite 'screenshot-reference' $powerShell $arguments -BlockedExitCodes @(2)
    }

    $xcode = Get-Command xcodebuild -ErrorAction SilentlyContinue
    if (-not $xcode -or -not $flutter) {
        Record-Suite 'ios-xctest' 'BLOCKED' 'macOS with Xcode and Flutter is required.'
        Record-Suite 'macos-xctest' 'BLOCKED' 'macOS with Xcode and Flutter is required.'
    }
    else {
        if ($IosDestination) {
            Invoke-TestSuite 'ios-xctest' $xcode.Source @('-workspace', 'ios/Runner.xcworkspace',
                '-scheme', 'Runner', '-destination', $IosDestination, 'test')
        }
        else {
            Record-Suite 'ios-xctest' 'BLOCKED' 'Pass -IosDestination with an Xcode test destination.'
        }
        Invoke-TestSuite 'macos-xctest' $xcode.Source @('-workspace', 'macos/Runner.xcworkspace',
            '-scheme', 'Runner', '-destination', 'platform=macOS', 'test')
    }
}
finally {
    Pop-Location
    $results | Export-Csv -LiteralPath (Join-Path $runDirectory 'suite-results.csv') -NoTypeInformation -Encoding UTF8
    $results | Select-Object Suite, Status, Detail | Format-Table -Wrap -AutoSize | Out-Host
    Write-Host "Suite reports: $runDirectory"
}

if ($results.Status -contains 'FAIL') { exit 1 }
if ($results.Status -contains 'BLOCKED') { exit 2 }
exit 0
