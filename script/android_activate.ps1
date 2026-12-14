
<#
.SYNOPSIS
Builds, verifies, installs, and launches Momentum's safe debug APK on an Android emulator.

.DESCRIPTION
Run the examples from the repository root. Resolves the Flutter project and Android SDK,
selects Java 17 or 21, and waits for the requested Android virtual device (AVD) to boot.
Creates a missing AVD with an Android 35 Google APIs x86_64 image and backs up orphaned
AVD files before recovery. Every run clears the Android and Flutter build outputs, fetches
dependencies, runs tests unless skipped, and builds a fresh APK. Test run reports and
local test dependencies are kept.

The script checks the APK size and timestamp, calculates its SHA256 and reads its
package ID. The script installs the verified APK while
preserving app data, and launches it on the selected emulator.
Use activate.ps1 -AndroidEmulator for an interactive run with hot reload.

.PARAMETER EmulatorId
Name of the AVD. Defaults to ANDROID_EMULATOR_ID when set, otherwise BubbleTimeAndroid.

.PARAMETER EntryPoint
Dart entry point relative to the project root. Defaults to FLUTTER_ENTRYPOINT when set,
otherwise lib/main.dart.

.PARAMETER SkipFlutterTests
Skips flutter test before building. Also enabled by SKIP_FLUTTER_TESTS=1.

.PARAMETER SkipFlutterClean
Deprecated. Accepted for compatibility with older commands. Every APK build is clean.

.EXAMPLE
.\script\android_activate.ps1

.EXAMPLE
.\script\android_activate.ps1 -EmulatorId Medium_Phone_API_37.0 -SkipFlutterTests
Use flutter emulators to list the available AVD names.

.EXAMPLE
.\script\android_activate.ps1 -EntryPoint lib/main.dart

.NOTES
Requires Windows PowerShell 5.1 or later, Flutter, Android SDK Platform-Tools, Build-Tools,
and an Android emulator. Creating an AVD also requires Android SDK Command-line Tools.
The SDK is selected from ANDROID_HOME, ANDROID_SDK_ROOT, or the local Android SDK folder.
Use FLUTTER_JDK_DIR to select a JDK. The script saves that JDK choice to Flutter's user settings.
The build log is flutter_android_build.log in the repository root.
#>

[CmdletBinding()]
param(
    [string]$EmulatorId = $env:ANDROID_EMULATOR_ID,
    [string]$EntryPoint = $(if ($env:FLUTTER_ENTRYPOINT) { $env:FLUTTER_ENTRYPOINT } else { 'lib/main.dart' }),
    [switch]$SkipFlutterTests = ($env:SKIP_FLUTTER_TESTS -eq '1'),
    [switch]$SkipFlutterClean = ($env:SKIP_FLUTTER_CLEAN -eq '1')
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Import-Module -Name (Join-Path $PSScriptRoot 'AndroidBuild.psm1') -ErrorAction Stop

# ---------------- CONFIGURATION ----------------

$desiredAvd = if ($EmulatorId) {
    $EmulatorId.Trim()
} else {
    'BubbleTimeAndroid'
}

$flutterFlavor = 'safe'

$skipTests = $SkipFlutterTests

$systemImage = 'system-images;android-35;google_apis;x86_64'

# ---------------- GENERAL HELPERS ----------------

function Section {
    param([string]$Title)

    Write-Host ""
    Write-Host "=====================================" -ForegroundColor Cyan
    Write-Host $Title -ForegroundColor Cyan
    Write-Host "=====================================" -ForegroundColor Cyan
}

function Check-Exit {
    param([string]$Activity)

    $exitCode = $LASTEXITCODE

    if ($exitCode -ne 0) {
        throw "$Activity failed (exit code $exitCode)."
    }
}

function Get-SdkRoot {
    $candidates = @(
        $env:ANDROID_HOME
        $env:ANDROID_SDK_ROOT
        "$env:LOCALAPPDATA\Android\Sdk"
    )

    foreach ($candidate in $candidates) {
        if ($candidate -and
            (Test-Path -LiteralPath $candidate -PathType Container)) {
            return $candidate
        }
    }

    throw 'Android SDK not found.'
}

function Get-AvdHome {
    if ($env:ANDROID_AVD_HOME) {
        return $env:ANDROID_AVD_HOME
    }

    if ($env:ANDROID_USER_HOME) {
        return (Join-Path $env:ANDROID_USER_HOME 'avd')
    }

    if ($env:ANDROID_SDK_HOME) {
        return (Join-Path $env:ANDROID_SDK_HOME '.android\avd')
    }

    return (Join-Path $env:USERPROFILE '.android\avd')
}

# ---------------- JAVA VALIDATION ----------------

function Get-JdkMajor {
    param([string]$JdkPath)

    if (-not $JdkPath) {
        return $null
    }

    $javaExe = Join-Path $JdkPath 'bin\java.exe'
    $releaseFile = Join-Path $JdkPath 'release'

    if (-not (Test-Path -LiteralPath $javaExe -PathType Leaf)) {
        return $null
    }

    if (-not (Test-Path -LiteralPath $releaseFile -PathType Leaf)) {
        return $null
    }

    $contents = Get-Content -LiteralPath $releaseFile -Raw

    if ($contents -match 'JAVA_VERSION="(?:1\.)?(\d+)') {
        return [int]$Matches[1]
    }

    return $null
}

function Find-CompatibleJdk {
    $candidates = New-Object System.Collections.Generic.List[string]

    foreach ($candidate in @(
        $env:FLUTTER_JDK_DIR
        $env:JAVA_HOME
        'C:\Program Files\Android\Android Studio\jbr'
    )) {
        if ($candidate) {
            $candidates.Add($candidate)
        }
    }

    foreach ($parent in @(
        'C:\Program Files\Eclipse Adoptium'
        'C:\Program Files\Microsoft'
        'C:\Program Files\Java'
    )) {
        if (Test-Path -LiteralPath $parent -PathType Container) {
            $dirs = Get-ChildItem -LiteralPath $parent `
                -Directory -ErrorAction SilentlyContinue

            foreach ($dir in $dirs) {
                $candidates.Add($dir.FullName)
            }
        }
    }

    foreach ($candidate in $candidates) {
        $major = Get-JdkMajor $candidate

        if ($major -in @(17, 21)) {
            return $candidate
        }
    }

    return $null
}

function Configure-CompatibleJava {
    Section '2. Validate Java and Gradle'

    $jdk = Find-CompatibleJdk

    if (-not $jdk) {
        throw @'
No compatible JDK 17 or 21 was found.

Your earlier Gradle log showed an error involving
Java version 25.0.2.

Install a JDK 17 or 21, or specify:

$env:FLUTTER_JDK_DIR = "C:\path\to\jdk-21"
'@
    }

    $major = Get-JdkMajor $jdk

    Write-Host "[OK] Java version: $major" -ForegroundColor Green
    Write-Host "[OK] JDK directory: $jdk"

    $env:JAVA_HOME = $jdk
    $env:Path = "$jdk\bin;$env:Path"

    # Set Java for Flutter's Android build system.
    # This persists Flutter's JDK setting.
    & flutter config "--jdk-dir=$jdk"
    Check-Exit 'Configuring Flutter Java'

    # Make Gradle use the same JDK in this process.
    $env:ORG_GRADLE_JAVA_HOME = $jdk

    $gradlew = Join-Path $projectRoot 'android\gradlew.bat'

    if (-not (Test-Path -LiteralPath $gradlew -PathType Leaf)) {
        throw "Gradle wrapper not found: $gradlew"
    }

    & $gradlew --stop
    Check-Exit 'Stopping Gradle daemons'

    & $gradlew --version
    Check-Exit 'Checking Gradle version'

    # Warn about an explicit Gradle JVM override.
    foreach ($propertiesFile in @(
        (Join-Path $projectRoot 'android\gradle.properties')
        (Join-Path $env:USERPROFILE '.gradle\gradle.properties')
    )) {
        if (Test-Path -LiteralPath $propertiesFile) {
            $overrides = @(
                Select-String -LiteralPath $propertiesFile `
                    -Pattern '^\s*org\.gradle\.java\.home\s*='
            )

            if ($overrides.Count -gt 0) {
                Write-Host "[WARN] Gradle JVM override in $propertiesFile" -ForegroundColor Yellow
                $overrides | ForEach-Object {
                    Write-Host "       $($_.Line)"
                }
            }
        }
    }
}

# ---------------- ANDROID AVD ----------------

function Get-AvdNames {
    param([string]$EmulatorExe)

    $output = @(& $EmulatorExe -list-avds)
    Check-Exit 'Listing Android emulators'

    foreach ($line in $output) {
        $name = ([string]$line).Trim()

        if ($name -match '^[A-Za-z0-9_.-]+$') {
            Write-Output $name
        }
    }
}

function Get-AvdProcesses {
    param([string]$AvdName)

    $escapedName = [regex]::Escape($AvdName)

    Get-CimInstance Win32_Process |
        Where-Object {
            $_.Name -match '^(emulator|qemu-system-.*)\.exe$' -and
            $_.CommandLine -and
            $_.CommandLine -match (
                '(?i)(?:-avd\s+|[/\\])' +
                $escapedName +
                '(?:\s|[\\/.]|$)'
            )
        }
}

function Repair-OrphanAvd {
    param(
        [string]$EmulatorExe,
        [string]$AvdName
    )

    $registered = @(Get-AvdNames $EmulatorExe)

    if ($registered -contains $AvdName) {
        return
    }

    $avdHomePath = Get-AvdHome

    if (-not (Test-Path -LiteralPath $avdHomePath)) {
        New-Item -ItemType Directory `
            -Path $avdHomePath -Force | Out-Null
    }

    $avdDirectory = Join-Path $avdHomePath "$AvdName.avd"
    $avdIni = Join-Path $avdHomePath "$AvdName.ini"

    $leftovers = @(
        @($avdDirectory, $avdIni) |
            Where-Object { Test-Path -LiteralPath $_ }
    )

    if ($leftovers.Count -eq 0) {
        return
    }

    Section 'Recover Incomplete Android Emulator'

    Write-Host '[WARN] Orphaned AVD files detected.' -ForegroundColor Yellow

    $running = @(Get-AvdProcesses $AvdName)

    if ($running.Count -gt 0) {
        $running |
            Select-Object ProcessId, Name, CommandLine |
            Format-Table -AutoSize |
            Out-Host

        throw "Close emulator '$AvdName' before recovery."
    }

    $timestamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'

    $backupDirectory = Join-Path $avdHomePath `
        "${AvdName}_Recovery_$timestamp"

    New-Item -ItemType Directory `
        -Path $backupDirectory `
        -ErrorAction Stop | Out-Null

    foreach ($path in $leftovers) {
        Write-Host "[BACKUP] $path"

        try {
            Move-Item -LiteralPath $path `
                -Destination $backupDirectory `
                -ErrorAction Stop
        }
        catch {
            throw "Could not back up '$path': $($_.Exception.Message)"
        }
    }

    foreach ($path in @($avdDirectory, $avdIni)) {
        if (Test-Path -LiteralPath $path) {
            throw "AVD directory still exists: $path"
        }
    }

    Write-Host "[OK] Backup: $backupDirectory" -ForegroundColor Green
}

function Ensure-AndroidAvd {
    param(
        [string]$EmulatorExe,
        [string]$AvdName,
        [string]$SdkRoot
    )

    $avds = @(Get-AvdNames $EmulatorExe)

    if ($avds -contains $AvdName) {
        Write-Host "[OK] Existing AVD: $AvdName" -ForegroundColor Green
        return
    }

    Repair-OrphanAvd $EmulatorExe $AvdName

    $sdkmanager = Join-Path $SdkRoot `
        'cmdline-tools\latest\bin\sdkmanager.bat'

    $avdmanager = Join-Path $SdkRoot `
        'cmdline-tools\latest\bin\avdmanager.bat'

    foreach ($tool in @($sdkmanager, $avdmanager)) {
        if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) {
            throw "Missing Android command-line tool: $tool"
        }
    }

    $imageFile = Join-Path $SdkRoot `
        'system-images\android-35\google_apis\x86_64\system.img'

    if (-not (Test-Path -LiteralPath $imageFile)) {
        Write-Host '[RUN] Installing Android system image'

        & $sdkmanager --install $systemImage | Out-Host
        Check-Exit 'Installing Android image'
    }

    Write-Host "[RUN] Creating AVD $AvdName"

    'no' | & $avdmanager create avd `
        --name $AvdName `
        --package $systemImage `
        --device pixel | Out-Host

    Check-Exit 'Creating Android AVD'

    $avds = @(Get-AvdNames $EmulatorExe)

    if ($avds -notcontains $AvdName) {
        throw "AVD '$AvdName' was not registered."
    }
}

# ---------------- ADB HELPERS ----------------

function Get-SelectedEmulator {
    param(
        [string]$AdbExe,
        [string]$AvdName
    )

    $deviceLines = @(& $AdbExe devices)
    Check-Exit 'Listing ADB devices'

    foreach ($line in $deviceLines) {
        if ($line -match '^(emulator-\d+)\s+device(?:\s|$)') {
            $serial = $Matches[1]

            $previousPreference = $ErrorActionPreference
            try {
                $ErrorActionPreference = 'Continue'
                $names = @(
                    & $AdbExe -s $serial emu avd name 2>$null
                )
                $nameExit = $LASTEXITCODE
            }
            finally {
                $ErrorActionPreference = $previousPreference
            }

            if ($nameExit -ne 0) {
                continue
            }

            $actualNames = @(
                $names |
                    ForEach-Object { ([string]$_).Trim() } |
                    Where-Object { $_ -and $_ -ne 'OK' }
            )

            if ($actualNames.Count -gt 0 -and
                $actualNames[0] -eq $AvdName) {
                return $serial
            }
        }
    }

    return $null
}

function Test-AndroidBoot {
    param(
        [string]$AdbExe,
        [string]$DeviceId
    )

    $previousPreference = $ErrorActionPreference

    try {
        $ErrorActionPreference = 'Continue'

        $result = @(
            & $AdbExe -s $DeviceId `
                shell getprop sys.boot_completed 2>$null
        )

        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }

    return (
        $exitCode -eq 0 -and
        ($result -join '').Trim() -eq '1'
    )
}

# ---------------- FLUTTER BUILD ----------------

function Build-SafeApk {
    param(
        [string]$EntryPoint,
        [string]$LogPath
    )

    Section 'Build Latest Safe Debug APK'

    Write-Host "[RUN] Building from $EntryPoint" -ForegroundColor Cyan

    # PowerShell 5.1 native stderr may be interpreted as
    # an error record with ErrorActionPreference=Stop.
    $previousPreference = $ErrorActionPreference

    try {
        $ErrorActionPreference = 'Continue'

        & flutter build apk `
            --debug `
            --flavor safe `
            --target $EntryPoint `
            --no-pub `
            -v 2>&1 |
            Tee-Object -FilePath $LogPath |
            Out-Host

        $buildExit = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }

    if ($buildExit -ne 0) {
        Write-Host '[ERROR] Flutter build failed.' -ForegroundColor Red

        if (Test-Path -LiteralPath $LogPath) {
            Write-Host '[DIAGNOSTIC] Last build log lines:'

            Get-Content -LiteralPath $LogPath -Tail 60 |
                Out-Host
        }

        throw "APK build failed. Log: $LogPath"
    }

    Write-Host '[OK] Flutter build command succeeded.' -ForegroundColor Green
}

# ---------------- MAIN SCRIPT ----------------

Push-Location -LiteralPath $projectRoot
try {
    # -------- STEP 1 --------

    Section '1. Validate Flutter Project and Android SDK'

    if ($desiredAvd -notmatch '^[A-Za-z0-9_.-]+$') {
        throw "Invalid emulator name: $desiredAvd"
    }

    if (-not (Test-Path -LiteralPath 'pubspec.yaml' -PathType Leaf)) {
        throw 'pubspec.yaml not found.'
    }

    if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
        throw 'Flutter not available in PATH.'
    }

    $mainFile = Join-Path $projectRoot $entryPoint

    if (-not (Test-Path -LiteralPath $mainFile -PathType Leaf)) {
        throw "Flutter entry point missing: $mainFile"
    }

    $sdk = Get-SdkRoot

    $emulatorExe = Join-Path $sdk 'emulator\emulator.exe'
    $adb = Join-Path $sdk 'platform-tools\adb.exe'

    foreach ($tool in @($emulatorExe, $adb)) {
        if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) {
            throw "Android SDK tool missing: $tool"
        }
    }

    Write-Host "[OK] Project: $projectRoot" -ForegroundColor Green
    Write-Host "[OK] SDK: $sdk"
    Write-Host "[OK] Entry: $entryPoint"

    # -------- STEP 2 --------

    Configure-CompatibleJava

    # -------- STEP 3 --------

    Section '3. Verify Android Virtual Device'

    Ensure-AndroidAvd $emulatorExe $desiredAvd $sdk

    # -------- STEP 4 --------

    Section '4. Start and Verify Android Emulator'

    $deviceId = Get-SelectedEmulator $adb $desiredAvd

    if (-not $deviceId) {
        $running = @(Get-AvdProcesses $desiredAvd)

        if ($running.Count -eq 0) {
            Write-Host "[RUN] Starting $desiredAvd"

            $process = Start-Process `
                -FilePath $emulatorExe `
                -ArgumentList @('-avd', $desiredAvd, '-no-snapshot-load') `
                -PassThru

            Start-Sleep -Seconds 3

            if ($process.HasExited) {
                throw "Emulator exited during startup."
            }
        }
        else {
            Write-Host '[INFO] Emulator process already exists.'
        }
    }

    $deadline = (Get-Date).AddMinutes(5)
    $ready = $false

    while ((Get-Date) -lt $deadline) {
        if (-not $deviceId) {
            $deviceId = Get-SelectedEmulator $adb $desiredAvd
        }

        if ($deviceId -and (Test-AndroidBoot $adb $deviceId)) {
            $ready = $true
            break
        }

        Write-Host "[WAIT] $desiredAvd booting..."
        Start-Sleep -Seconds 5
    }

    if (-not $ready) {
        & $adb devices -l | Out-Host
        throw "Emulator '$desiredAvd' failed to boot."
    }

    Write-Host "[OK] Boot completed: $deviceId" -ForegroundColor Green

    # -------- STEP 5 --------

    Section '5. Verify Flutter Source and Git Branch'

    Write-Host "[INFO] Source: $mainFile"

    if (Get-Command git -ErrorAction SilentlyContinue) {
        $branch = & git branch --show-current 2>$null
        Write-Host "[INFO] Branch: $branch"

        & git status --short | Out-Host
    }

    Get-ChildItem (Join-Path $projectRoot 'lib') `
        -Recurse -Filter '*.dart' |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 10 FullName, LastWriteTime |
        Format-Table -AutoSize |
        Out-Host

    # -------- STEP 6 --------

    Section '6. Clean Build Outputs and Refresh Flutter Dependencies'

    if ($SkipFlutterClean) {
        Write-Warning 'SkipFlutterClean is deprecated. Every APK build starts clean.'
    }

    Clear-AndroidBuildOutputs -ProjectRoot $projectRoot

    & flutter pub get
    Check-Exit 'flutter pub get'

    if (-not $skipTests) {
        Section 'Flutter Tests'

        & flutter test
        Check-Exit 'flutter test'
    }

    # -------- STEP 7 --------

    $buildStartedUtc = [DateTime]::UtcNow

    $logPath = Join-Path $projectRoot `
        'flutter_android_build.log'

    Build-SafeApk $entryPoint $logPath

    # -------- STEP 8 --------

    Section '8. Validate Generated APK'

    $apkPath = Join-Path $projectRoot `
        'build\app\outputs\flutter-apk\app-safe-debug.apk'

    if (-not (Test-Path -LiteralPath $apkPath -PathType Leaf)) {
        Write-Host '[DIAGNOSTIC] APK files:'

        Get-ChildItem (Join-Path $projectRoot 'build') `
            -Recurse -Filter '*.apk' `
            -ErrorAction SilentlyContinue |
            Select-Object FullName, Length, LastWriteTime |
            Format-Table -AutoSize |
            Out-Host

        throw "Expected APK not found: $apkPath"
    }

    $apkInfo = Get-Item -LiteralPath $apkPath

    if ($apkInfo.Length -le 0) {
        throw 'Generated APK is empty.'
    }

    if ($apkInfo.LastWriteTimeUtc -lt $buildStartedUtc.AddSeconds(-3)) {
        throw 'APK timestamp is older than the current clean build.'
    }

    $apkHash = Get-FileHash -LiteralPath $apkPath -Algorithm SHA256

    Write-Host '[OK] APK file is present and nonempty.' -ForegroundColor Green
    Write-Host "[OK] File: $apkPath"
    Write-Host "[OK] Size: $([math]::Round($apkInfo.Length / 1MB, 2)) MB"
    Write-Host "[OK] SHA256: $($apkHash.Hash)"

    # -------- STEP 9 --------

    Section '9. Identify Android Package'

    $buildToolsRoot = Join-Path $sdk 'build-tools'

    if (-not (Test-Path -LiteralPath $buildToolsRoot)) {
        throw "Android SDK build-tools directory missing."
    }

    $aapt = Get-ChildItem -LiteralPath $buildToolsRoot `
        -Filter 'aapt.exe' -Recurse `
        -ErrorAction SilentlyContinue |
        Sort-Object {
            try {
                [version]$_.Directory.Name
            }
            catch {
                [version]'0.0'
            }
        } -Descending |
        Select-Object -First 1

    if (-not $aapt) {
        throw 'aapt.exe not found. Install Android SDK Build-Tools.'
    }

    $badging = @(& $aapt.FullName dump badging $apkPath)
    Check-Exit 'Reading APK metadata'

    $packageLine = $badging |
        Where-Object { $_ -match "^package: name='" } |
        Select-Object -First 1

    if (-not $packageLine -or
        $packageLine -notmatch "name='([^']+)'") {
        throw 'Unable to identify Android package name.'
    }

    $packageName = $Matches[1]
    if ($packageName -cne 'com.example.momentum.dev') {
        throw "Expected the Momentum development APK, found '$packageName'."
    }

    Write-Host "[OK] Package: $packageName" -ForegroundColor Green

    # -------- STEP 10 --------

    Section '10. Install Updated APK on Emulator'

    $currentDevice = Get-SelectedEmulator $adb $desiredAvd

    if (-not $currentDevice) {
        throw 'Android emulator disconnected during build.'
    }

    if (-not (Test-AndroidBoot $adb $currentDevice)) {
        throw 'Android emulator is no longer fully booted.'
    }

    & $adb -s $currentDevice shell am force-stop $packageName
    Check-Exit 'Stopping old application'

    # Replace installed APK while preserving user data.
    & $adb -s $currentDevice install -r $apkPath
    Check-Exit 'Installing APK'

    $installedPaths = @(
        & $adb -s $currentDevice shell pm path $packageName
    )

    Check-Exit 'Verifying installed application'

    if (-not ($installedPaths -match 'package:')) {
        throw 'Android package not found after installation.'
    }

    Write-Host '[OK] Updated APK installed.' -ForegroundColor Green

    # -------- STEP 11 --------

    Section '11. Launch Updated Flutter App'

    # Monkey writes its normal argument trace to stderr on Android.
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $launchOutput = @(
            & $adb -s $currentDevice shell monkey `
                -p $packageName `
                -c android.intent.category.LAUNCHER 1 2>&1 |
                ForEach-Object { $_.ToString() }
        )
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }

    $launchOutput | Out-Host
    Check-Exit 'Launching Android app'

    if (($launchOutput -join "`n") -match
        'No activities found|monkey aborted') {
        throw 'No launchable Android activity found.'
    }

    Start-Sleep -Seconds 3

    $appInfo = @(
        & $adb -s $currentDevice shell dumpsys package $packageName
    )

    Check-Exit 'Reading application metadata'

    $appInfo |
        Select-String -Pattern 'lastUpdateTime|versionName|versionCode' |
        Select-Object -First 5 |
        Out-Host

    Section 'Deployment Summary'

    Write-Host "[OK] APK installation and launch command completed." -ForegroundColor Green
    Write-Host "[INFO] Source: $mainFile"
    Write-Host "[INFO] Flavor: safe"
    Write-Host "[INFO] Emulator: $currentDevice"
    Write-Host "[INFO] Package: $packageName"
    Write-Host "[INFO] APK: $apkPath"
    Write-Host "[INFO] SHA256: $($apkHash.Hash)"

    Write-Host ""
    Write-Host '[INFO] Hot reload requires a Flutter run session:'
    Write-Host "flutter run --debug --flavor safe -t $entryPoint -d $currentDevice"

    Section 'Flutter Deployment Finished'
}
catch {
    Write-Host ""
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    Pop-Location
}
