<#
.SYNOPSIS
Starts Momentum on Windows, in Chrome, or on an Android emulator, or builds Android APKs.

.DESCRIPTION
Run the examples from the repository root. The script resolves the root from its own location.
With no switches, it stops matching local app and Flutter processes, clears generated build
and tool caches, restores dependencies, runs Flutter tests, and launches the Windows app.
After the Windows run ends it attempts to launch the app on a configured Android emulator.

.PARAMETER Chrome
Opens an independent PowerShell window and runs Flutter on Chrome with hot reload.

.PARAMETER AndroidEmulator
Opens an independent PowerShell window, selects an AVD through Flutter, waits for Android
to boot, and runs the safe flavor in debug mode.

.PARAMETER AndroidApks
Builds the safe debug and release APKs in build/app/outputs/flutter-apk.

.PARAMETER RunInCurrentTerminal
Runs the Android emulator session in the calling terminal. Used internally by the launcher
to keep the child terminal from opening another window.

.EXAMPLE
.\script\activate.ps1

.EXAMPLE
.\script\activate.ps1 -Chrome

.EXAMPLE
.\script\activate.ps1 -AndroidEmulator

.EXAMPLE
.\script\activate.ps1 -AndroidEmulator -RunInCurrentTerminal

.EXAMPLE
.\script\activate.ps1 -AndroidApks

.NOTES
Use one launch switch at a time. Set ANDROID_EMULATOR_ID to choose a configured AVD.
Android build setup updates the project's Gradle, Android Gradle Plugin, and Kotlin versions.
FLUTTER_JDK_DIR selects a JDK and saves it to the user's Flutter settings. The emulator
launch requires Android SDK Platform-Tools. The Windows setup requires plugin symlink support.
#>

[CmdletBinding()]
param(
    [switch]$Chrome,
    [switch]$AndroidApks,
    [switch]$AndroidEmulator,
    [Parameter(DontShow = $true)]
    [switch]$RunInCurrentTerminal
)

if (@($Chrome, $AndroidApks, $AndroidEmulator).Where({ $_ }).Count -gt 1) {
    throw 'Choose one of -Chrome, -AndroidApks, or -AndroidEmulator.'
}

Write-Host "====================================="
Write-Host "Branch Pull setup Started."
Write-Host "====================================="
Write-Host "====================================="
# $BRANCH_NAME = "main"
# # $BRANCH_NAME = "codex/propose-production-ready-architecture-for-app"
# # $BRANCH_NAME = "codex/add-log-earn-dashboard"

# git fetch origin
# git checkout $BRANCH_NAME
# git pull origin $BRANCH_NAME
Write-Host "====================================="
Write-Host "Branch Pull setup completed."
Write-Host "====================================="

Write-Host "====================================="
Write-Host "Environment setup Started."
Write-Host "====================================="

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    throw 'Flutter must be on PATH to activate the app.'
}

$projectRoot = (Resolve-Path -LiteralPath (Split-Path -Parent $PSScriptRoot)).ProviderPath

if ($Chrome -or ($AndroidEmulator -and -not $RunInCurrentTerminal)) {
    $terminalCommand = if ($Chrome) {
        '$Host.UI.RawUI.WindowTitle = ''Momentum - Chrome''; flutter run -d chrome'
    }
    else {
        $scriptPath = $PSCommandPath.Replace("'", "''")
        '$Host.UI.RawUI.WindowTitle = ''Momentum - Android Emulator''; & ''{0}'' -AndroidEmulator -RunInCurrentTerminal' -f $scriptPath
    }
    $encodedCommand = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($terminalCommand))
    Start-Process -FilePath 'powershell.exe' `
        -ArgumentList @('-NoLogo', '-NoProfile', '-NoExit', '-EncodedCommand', $encodedCommand) `
        -WorkingDirectory $projectRoot `
        -WindowStyle Normal `
        -ErrorAction Stop
    return
}

$projectPrefix = $projectRoot + [System.IO.Path]::DirectorySeparatorChar

function Update-AndroidBuildToolchain {
    $wrapper = Join-Path $projectRoot 'android\gradle\wrapper\gradle-wrapper.properties'
    $settings = Join-Path $projectRoot 'android\settings.gradle.kts'

    $wrapperText = [System.IO.File]::ReadAllText($wrapper)
    $settingsText = [System.IO.File]::ReadAllText($settings)
    $wrapperVersion = '(?m)^(distributionUrl=.*?/gradle-)[\d.]+(-all\.zip)'
    $agpVersion = '(id\("com\.android\.application"\)\s+version\s+")[^"]+'
    $kotlinVersion = '(id\("org\.jetbrains\.kotlin\.android"\)\s+version\s+")[^"]+'

    if ($wrapperText -notmatch $wrapperVersion -or
        $settingsText -notmatch $agpVersion -or
        $settingsText -notmatch $kotlinVersion) {
        throw 'Could not locate the Gradle, Android Gradle Plugin, and Kotlin version declarations.'
    }

    $updatedWrapper = $wrapperText -replace $wrapperVersion, '${1}9.5.0$2'
    $updatedSettings = $settingsText -replace $agpVersion, '${1}9.3.1'
    $updatedSettings = $updatedSettings -replace $kotlinVersion, '${1}2.4.20'

    $jdk = $env:FLUTTER_JDK_DIR
    if (-not $jdk) {
        $portableJdk = Join-Path $env:TEMP 'codex-voice-qa-jdk21'
        $jdk = Get-ChildItem -LiteralPath $portableJdk -Directory -ErrorAction SilentlyContinue |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe') -PathType Leaf } |
            Select-Object -First 1 -ExpandProperty FullName
    }

    if ($jdk) {
        if (-not (Test-Path -LiteralPath (Join-Path $jdk 'bin\java.exe') -PathType Leaf)) {
            throw "Java executable not found in '$jdk'. Check FLUTTER_JDK_DIR."
        }
        & flutter config "--jdk-dir=$jdk"
        if ($LASTEXITCODE -ne 0) {
            throw "Flutter could not configure JDK '$jdk'."
        }
        $env:JAVA_HOME = $jdk
    }

    if ($updatedWrapper -cne $wrapperText) {
        [System.IO.File]::WriteAllText($wrapper, $updatedWrapper)
    }
    if ($updatedSettings -cne $settingsText) {
        [System.IO.File]::WriteAllText($settings, $updatedSettings)
    }
    Write-Host '[ok] Android toolchain versions: Gradle 9.5.0, AGP 9.3.1, Kotlin 2.4.20.'
}

function Assert-PluginSymlinkSupport {
    if (-not ('MomentumActivation.WindowsSymlink' -as [type])) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System.IO;
using System.Runtime.InteropServices;

namespace MomentumActivation
{
    public static class WindowsSymlink
    {
        private const uint DirectoryLink = 1;
        private const uint AllowUnprivilegedCreate = 2;

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.U1)]
        private static extern bool CreateSymbolicLink(string linkPath, string targetPath, uint flags);

        public static int ProbeDirectoryLink(string linkPath, string targetPath)
        {
            if (!CreateSymbolicLink(linkPath, targetPath, DirectoryLink | AllowUnprivilegedCreate))
            {
                return Marshal.GetLastWin32Error();
            }

            Directory.Delete(linkPath);
            return 0;
        }
    }
}
'@
    }

    $probePath = Join-Path $projectRoot ('.flutter-symlink-check-' + [guid]::NewGuid().ToString('N'))
    $symlinkError = [MomentumActivation.WindowsSymlink]::ProbeDirectoryLink($probePath, $PSScriptRoot)
    if ($symlinkError -eq 1314) {
        throw @'
Flutter needs permission to create Windows plugin symlinks.
Run Start-Process 'ms-settings:developers', enable Developer Mode, and rerun this script.
'@
    }
    if ($symlinkError -ne 0) {
        $reason = [System.ComponentModel.Win32Exception]::new($symlinkError).Message
        throw "Could not create a Flutter plugin symlink in '$projectRoot'. Windows error $symlinkError ($reason)."
    }
}

function Stop-ProcessIfRunning {
    param([Parameter(Mandatory = $true)] [string]$ImageName)

    taskkill /F /IM $ImageName 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[ok] stopped $ImageName"
    }
}

function Remove-GeneratedPath {
    param([Parameter(Mandatory = $true)] [string]$Path)

    $target = Join-Path $projectRoot $Path
    if (-not (Test-Path -LiteralPath $target)) {
        return
    }

    $resolvedTarget = (Resolve-Path -LiteralPath $target).Path
    if (-not $resolvedTarget.StartsWith($projectPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to remove path outside repository: $resolvedTarget"
    }

    Remove-Item -LiteralPath $resolvedTarget -Recurse -Force
    Write-Host "[ok] removed generated path $Path"
}

function Get-AndroidEmulatorSerial {
    param([string]$Adb, [string]$EmulatorId)

    $deviceLines = @(& $Adb devices)
    if ($LASTEXITCODE -ne 0) {
        throw 'ADB could not list Android devices.'
    }

    foreach ($line in $deviceLines) {
        if ($line -match '^(emulator-\d+)\s+(?:device|offline)(?:\s|$)') {
            $serial = $Matches[1]
            $avdName = & $Adb -s $serial emu avd name 2>$null | Select-Object -First 1
            if ($LASTEXITCODE -eq 0 -and "$avdName".Trim() -eq $EmulatorId) {
                return $serial
            }
        }
    }
}

function Start-AndroidEmulator {
    $emulatorOutput = @(flutter emulators)
    if ($LASTEXITCODE -ne 0) {
        throw 'Flutter could not list Android emulators.'
    }

    $requestedEmulator = "$env:ANDROID_EMULATOR_ID".Trim()
    $emulatorId = foreach ($line in $emulatorOutput) {
        # Match Flutter's repeated column separator across console encodings.
        if ($line -match '^\s*(?<id>\S+)\s+(?<separator>\S+)\s+.*\s+\k<separator>\s+android\s*$' -and
            (-not $requestedEmulator -or $Matches.id -eq $requestedEmulator)) {
            $Matches.id
            break
        }
    }
    if (-not $emulatorId) {
        if ($requestedEmulator) {
            throw "Android emulator '$requestedEmulator' is missing from 'flutter emulators'."
        }
        throw "No Android emulator is configured. Check 'flutter emulators'."
    }

    $adb = Get-Command adb.exe -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty Source
    if (-not $adb) {
        foreach ($sdk in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, "$env:LOCALAPPDATA\Android\Sdk")) {
            if (-not $sdk) { continue }
            $candidate = Join-Path $sdk 'platform-tools\adb.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $adb = $candidate
                break
            }
        }
    }
    if (-not $adb) {
        throw 'ADB was not found. Install Android SDK Platform-Tools or add adb to PATH.'
    }

    $deviceId = Get-AndroidEmulatorSerial $adb $emulatorId
    if ($deviceId) {
        Write-Host "Using running Android emulator '$emulatorId'."
    }
    else {
        Write-Host "Launching Android emulator '$emulatorId'."
        $launchOutput = @(flutter emulators --launch $emulatorId)
        $launchExitCode = $LASTEXITCODE
        $launchOutput | Out-Host
        if ($launchExitCode -ne 0 -or $launchOutput -match '^\s*No emulator found that matches') {
            throw "Flutter could not launch '$emulatorId'."
        }
    }

    $deadline = (Get-Date).AddMinutes(5)
    while ((Get-Date) -lt $deadline) {
        $deviceId = Get-AndroidEmulatorSerial $adb $emulatorId
        if ($deviceId) {
            $boot = & $adb -s $deviceId shell getprop sys.boot_completed 2>$null
            if ($LASTEXITCODE -eq 0 -and "$boot".Trim() -eq '1') {
                return $deviceId
            }
        }

        Write-Host "Waiting for '$emulatorId' to finish booting..."
        Start-Sleep -Seconds 5
    }

    throw "Android emulator '$emulatorId' did not finish booting within five minutes."
}

Push-Location -LiteralPath $projectRoot
try {
    if ($AndroidEmulator) {
        Update-AndroidBuildToolchain
        $androidDeviceId = Start-AndroidEmulator
        Write-Host "Running the app on Android device '$androidDeviceId'."
        flutter run --flavor safe -d $androidDeviceId
        exit $LASTEXITCODE
    }

    if ($AndroidApks) {
        Update-AndroidBuildToolchain

        foreach ($buildMode in @('debug', 'release')) {
            # Regenerate plugin registration for each build mode.
            flutter build apk --flavor safe "--$buildMode"
            if ($LASTEXITCODE -ne 0) {
                exit $LASTEXITCODE
            }
        }
        return
    }

    Assert-PluginSymlinkSupport

    Stop-ProcessIfRunning "momentum.exe"
    Stop-ProcessIfRunning "flutter_tester.exe"
    Stop-ProcessIfRunning "dart.exe"

    if (Test-Path -LiteralPath ".\android\gradlew.bat") {
        Update-AndroidBuildToolchain
        Push-Location ".\android"
        try {
            .\gradlew.bat --stop
        }
        finally {
            Pop-Location
        }
    }

    Remove-GeneratedPath "build"
    Remove-GeneratedPath ".dart_tool"
    Remove-GeneratedPath "android\.gradle"
    Remove-GeneratedPath "android\.kotlin"

    flutter clean
    flutter pub get
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
    # flutter analyze   # Flutter SDK is not installed in this environment (flutter: command not found).
    # flutter test      # Flutter SDK is not installed in this environment (flutter: command not found).



    Write-Host ""
    Write-Host "====================================="
    Write-Host "Environment setup completed."
    Write-Host "====================================="
    Write-Host "Application Running"

    flutter test

    Write-Host ""
    Write-Host "====================================="
    Write-Host "Testing completed."
    Write-Host "====================================="
    Write-Host "Application Running"


    flutter config --enable-windows-desktop
    flutter config --enable-web
    flutter create .
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
    flutter run -d windows
    $windowsExitCode = $LASTEXITCODE

    try {
        $androidDeviceId = Start-AndroidEmulator
    }
    catch {
        Write-Warning "Android run skipped. $($_.Exception.Message)"
        exit $windowsExitCode
    }

    Write-Host "Running the app on Android device '$androidDeviceId'."
    flutter run --flavor safe -d $androidDeviceId

    # Default build for easy installation with Play Protect
    # flutter build apk --release --flavor safe
}
finally {
    Pop-Location
}
