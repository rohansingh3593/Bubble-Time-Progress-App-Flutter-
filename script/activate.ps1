<#
.SYNOPSIS
Starts Momentum on Windows, in Chrome, or on an Android emulator, or builds Android APKs.

.DESCRIPTION
Run the examples from the repository root. The script resolves the root from its own location.
With no switches, it restores dependencies, runs Flutter tests, and launches Chrome.
After Chrome closes, it attempts to launch a configured Android emulator.

.PARAMETER Chrome
Opens an independent PowerShell window and runs Flutter on Chrome with hot reload.

.PARAMETER Windows
Runs the native Windows app in the current terminal.

.PARAMETER AndroidEmulator
Opens an independent PowerShell window, selects an AVD through Flutter, waits for Android
to boot, and runs the safe flavor in debug mode.

.PARAMETER AndroidApks
Cleans generated outputs before each safe APK build. Saves the fresh debug and profile
APKs for local testing in artifacts/apk and keeps local test reports.

.PARAMETER AndroidDebugKeystore
Path to the existing keystore for the safe debug APK.

.PARAMETER AndroidUpdateSignerSha256
Optional 64-character SHA-256 fingerprint of the installed app's signing certificate.
Requires AndroidDebugKeystore. A mismatch stops the build before cleaning its outputs.

.PARAMETER RunInCurrentTerminal
Runs the Chrome or Android emulator session in the calling terminal. Used internally by the launcher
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

.EXAMPLE
.\script\activate.ps1 -AndroidApks -AndroidDebugKeystore 'C:\Signing\original-debug.keystore'

.NOTES
Use one launch switch at a time. Set ANDROID_EMULATOR_ID to choose a configured AVD.
Android builds use the project's checked-in Gradle, Android Gradle Plugin, and Kotlin versions.
FLUTTER_JDK_DIR selects a JDK and saves it to the user's Flutter settings. The emulator
launch requires Android SDK Platform-Tools. The Windows setup requires plugin symlink support.
#>

[CmdletBinding()]
param(
    [switch]$Chrome,
    [switch]$Windows,
    [switch]$AndroidApks,
    [switch]$AndroidEmulator,
    [string]$AndroidDebugKeystore,
    [ValidatePattern('^[0-9a-fA-F]{64}$')]
    [string]$AndroidUpdateSignerSha256,
    [Parameter(DontShow = $true)]
    [switch]$RunInCurrentTerminal
)

if (@($Chrome, $Windows, $AndroidApks, $AndroidEmulator).Where({ $_ }).Count -gt 1) {
    throw 'Choose one of -Chrome, -Windows, -AndroidApks, or -AndroidEmulator.'
}
if ($PSBoundParameters.ContainsKey('AndroidDebugKeystore') -and
    [string]::IsNullOrWhiteSpace($AndroidDebugKeystore)) {
    throw 'The keystore path is blank. Enter the full path to the original debug.keystore.'
}
if (($AndroidDebugKeystore -or $AndroidUpdateSignerSha256) -and -not $AndroidApks) {
    throw 'Android signing options require -AndroidApks.'
}
if ($AndroidUpdateSignerSha256 -and -not $AndroidDebugKeystore) {
    throw '-AndroidUpdateSignerSha256 requires -AndroidDebugKeystore.'
}
if ($AndroidDebugKeystore) {
    $keystore = Get-Item -LiteralPath $AndroidDebugKeystore -ErrorAction Stop
    if ($keystore -isnot [IO.FileInfo]) { throw 'AndroidDebugKeystore must name a keystore file.' }
    if ($keystore.Length -eq 0) { throw "The keystore file is empty: $($keystore.FullName)" }
    $AndroidDebugKeystore = $keystore.FullName
}

Write-Host "====================================="
Write-Host "Environment setup Started."
Write-Host "====================================="

$projectRoot = (Resolve-Path -LiteralPath (Split-Path -Parent $PSScriptRoot)).ProviderPath
$ErrorActionPreference = 'Stop'
try {
    Import-Module -Name (Join-Path $PSScriptRoot 'LaunchChecks.psm1')
    $android = $AndroidEmulator -or $AndroidApks
    Assert-MomentumLaunchInputs -ProjectRoot $projectRoot -Android:$android -SkipVoiceModel:(-not ($Windows -or $android))
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

if (($Chrome -or $AndroidEmulator) -and -not $RunInCurrentTerminal) {
    $mode = if ($Chrome) { '-Chrome' } else { '-AndroidEmulator' }
    $scriptPath = $PSCommandPath.Replace("'", "''")
    $terminalCommand = '& ''{0}'' {1} -RunInCurrentTerminal' -f $scriptPath, $mode
    $encodedCommand = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($terminalCommand))
    Start-Process -FilePath 'powershell.exe' `
        -ArgumentList @('-NoLogo', '-NoProfile', '-NoExit', '-EncodedCommand', $encodedCommand) `
        -WorkingDirectory $projectRoot `
        -WindowStyle Normal `
        -ErrorAction Stop
    return
}

function Set-RequestedFlutterJdk {
    if (-not $env:FLUTTER_JDK_DIR) { return }

    $jdk = $env:FLUTTER_JDK_DIR
    if (-not (Test-Path -LiteralPath (Join-Path $jdk 'bin\java.exe') -PathType Leaf)) {
        throw "Java executable not found in '$jdk'. Check FLUTTER_JDK_DIR."
    }
    & flutter config "--jdk-dir=$jdk"
    if ($LASTEXITCODE -ne 0) {
        throw "Flutter could not configure JDK '$jdk'."
    }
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

function Get-AndroidEmulatorSerial {
    param([string]$Adb, [string]$EmulatorId)

    $deviceLines = @(& $Adb devices)
    if ($LASTEXITCODE -ne 0) {
        throw 'ADB could not list Android devices.'
    }

    foreach ($line in $deviceLines) {
        if ($line -match '^(emulator-\d+)\s+device(?:\s|$)') {
            $serial = $Matches[1]
            $avdName = @(& $Adb -s $serial emu avd name 2>$null |
                ForEach-Object { $_.Trim() } | Where-Object { $_ })
            if ($LASTEXITCODE -eq 0 -and $avdName.Count -eq 2 -and
                $avdName[0] -ceq $EmulatorId -and $avdName[1] -ceq 'OK') {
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
    $restoreHelp = 'Check Flutter and package access, then run flutter pub get and retry.'
    $androidHelp = 'Run flutter doctor -v. Check the JDK, Android SDK, emulator, and offline voice assets, then retry.'
    if ($AndroidEmulator) {
        Set-RequestedFlutterJdk
        $androidDeviceId = Start-AndroidEmulator
        Start-MomentumLocalWeb -Serial $androidDeviceId
        Write-Host "Running the app on Android device '$androidDeviceId'."
        Invoke-MomentumFlutter @('run', '--flavor', 'safe', '-d', $androidDeviceId) 'Android launch' $androidHelp
        return
    }

    if ($AndroidApks) {
        Set-RequestedFlutterJdk
        Import-Module -Name (Join-Path $PSScriptRoot 'AndroidBuild.psm1') -ErrorAction Stop

        if ($AndroidDebugKeystore) {
            $keytool = if ($env:JAVA_HOME) {
                Join-Path $env:JAVA_HOME 'bin\keytool.exe'
            } else {
                (Get-Command keytool.exe -CommandType Application -ErrorAction Stop).Source
            }
            $keytoolArguments = @('-J-Duser.language=en', '-list', '-v', '-keystore', $AndroidDebugKeystore,
                '-alias', 'androiddebugkey', '-storepass', 'android')
            $cert = @(& $keytool @keytoolArguments)
            if ($LASTEXITCODE -ne 0) { throw 'Could not read the Android debug signing certificate.' }

            $match = [regex]::Match(($cert -join [char]10), '(?m)^\s*SHA256:\s*([0-9A-Fa-f:]+)[ \t]*$')
            if (-not $match.Success) { throw 'The debug keystore certificate has no readable SHA-256 fingerprint.' }
            $actualSigner = $match.Groups[1].Value.Replace(':', '')
            if ($AndroidUpdateSignerSha256 -and $actualSigner -ne $AndroidUpdateSignerSha256) {
                throw "The selected keystore does not match the installed app's signing certificate."
            }
            Write-Host "[OK] Android debug signing certificate SHA-256: $actualSigner"
        }

        $outputDirectory = Join-Path $projectRoot 'build\app\outputs\flutter-apk'
        $debugApkName = 'app-safe-debug.apk'
        $stagingPath = Join-Path ([IO.Path]::GetTempPath()) "momentum-apks-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $stagingPath -ErrorAction Stop | Out-Null
        $stagedDebugApk = Join-Path $stagingPath $debugApkName
        $previousKeystore = $env:MOMENTUM_ANDROID_DEBUG_KEYSTORE

        try {
            if ($AndroidDebugKeystore) {
                $env:MOMENTUM_ANDROID_DEBUG_KEYSTORE = $AndroidDebugKeystore
            }
            foreach ($buildMode in @('debug', 'profile')) {
                Write-Host "[run] Clean and build safe $buildMode APK"
                Clear-AndroidBuildOutputs -ProjectRoot $projectRoot
                $buildStartedUtc = [DateTime]::UtcNow
                Invoke-MomentumFlutter @('build', 'apk', '--flavor', 'safe', "--$buildMode") "Safe $buildMode APK build" 'Correct the reported toolchain, offline asset, or signing error and retry.'

                $apk = Get-Item -LiteralPath (Join-Path $outputDirectory "app-safe-$buildMode.apk") -ErrorAction Stop
                if ($apk.PSIsContainer -or $apk.Length -le 0 -or
                    $apk.LastWriteTimeUtc -lt $buildStartedUtc.AddSeconds(-3)) {
                    throw "Safe $buildMode build did not generate a fresh APK."
                }

                if ($buildMode -eq 'debug') {
                    # Save the debug APK while the profile build clears the output directory.
                    Move-Item -LiteralPath $apk.FullName -Destination $stagedDebugApk -ErrorAction Stop
                }
            }
        }
        finally {
            $env:MOMENTUM_ANDROID_DEBUG_KEYSTORE = $previousKeystore
            if (Test-Path -LiteralPath $stagedDebugApk -PathType Leaf) {
                New-Item -ItemType Directory -Path $outputDirectory -Force -ErrorAction Stop | Out-Null
                Move-Item -LiteralPath $stagedDebugApk -Destination (Join-Path $outputDirectory $debugApkName) -ErrorAction Stop
            }
            Remove-Item -LiteralPath $stagingPath -ErrorAction Stop
        }

        $localApkDirectory = Join-Path $projectRoot 'artifacts\apk'
        New-Item -ItemType Directory -Path $localApkDirectory -Force -ErrorAction Stop | Out-Null
        foreach ($apkName in @($debugApkName, 'app-safe-profile.apk')) {
            $localApkPath = Join-Path $localApkDirectory $apkName
            Copy-Item -LiteralPath (Join-Path $outputDirectory $apkName) -Destination $localApkPath -Force -ErrorAction Stop
            Write-Host "[OK] Local testing APK: $localApkPath"
        }
        return
    }

    if ($Windows) { Assert-PluginSymlinkSupport }
    Invoke-MomentumFlutter @('pub', 'get') 'Flutter dependency restore' $restoreHelp
    if (-not ($Chrome -or $Windows)) {
        Invoke-MomentumFlutter @('test', '--no-pub') 'Flutter tests' 'Fix the first failed test before launching Momentum.'
    }
    $device = if ($Windows) { 'windows' } else { 'chrome' }
    Invoke-MomentumFlutter @('run', '-d', $device, '--no-pub') "$device launch" 'Run flutter doctor -v and flutter devices. Check the toolchain and selected device.'
    if ($Chrome -or $Windows) { return }

    try {
        Assert-MomentumLaunchInputs -ProjectRoot $projectRoot -Android
        Set-RequestedFlutterJdk
        $androidDeviceId = Start-AndroidEmulator
    }
    catch {
        Write-Warning "Optional Android launch skipped. $($_.Exception.Message) Retry explicitly with .\script\activate.ps1 -AndroidEmulator -RunInCurrentTerminal."
        return
    }

    Start-MomentumLocalWeb -Serial $androidDeviceId
    Write-Host "Running the app on Android device '$androidDeviceId'."
    Invoke-MomentumFlutter @('run', '--flavor', 'safe', '-d', $androidDeviceId) 'Android launch' $androidHelp
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    Pop-Location
}
