param(
    [switch]$Chrome
)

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

if ($Chrome) {
    $chromeCommand = '$Host.UI.RawUI.WindowTitle = ''Momentum - Chrome''; flutter run -d chrome'
    Start-Process -FilePath 'powershell.exe' `
        -ArgumentList @('-NoLogo', '-NoProfile', '-NoExit', '-Command', $chromeCommand) `
        -WorkingDirectory $projectRoot `
        -WindowStyle Normal `
        -ErrorAction Stop
    return
}

$projectPrefix = $projectRoot + [System.IO.Path]::DirectorySeparatorChar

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

Push-Location -LiteralPath $projectRoot
try {
    Assert-PluginSymlinkSupport

    Stop-ProcessIfRunning "momentum.exe"
    Stop-ProcessIfRunning "flutter_tester.exe"
    Stop-ProcessIfRunning "dart.exe"

    if (Test-Path -LiteralPath ".\android\gradlew.bat") {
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

    $emulatorOutput = flutter emulators
    if ($LASTEXITCODE -ne 0) {
        Write-Warning 'Android run skipped because Flutter could not list emulators.'
        exit $windowsExitCode
    }

    # Match Flutter's repeated column separator regardless of console encoding.
    $emulatorIds = @(
        foreach ($line in $emulatorOutput) {
            if ($line -match '^\s*(?<id>\S+)\s+(?<separator>\S+)\s+.*\s+\k<separator>\s+android\s*$') {
                $Matches.id
            }
        }
    )

    $requestedEmulator = "$env:ANDROID_EMULATOR_ID".Trim()
    $emulatorId = $emulatorIds |
        Where-Object { -not $requestedEmulator -or $_ -eq $requestedEmulator } |
        Select-Object -First 1

    if (-not $emulatorId) {
        if ($requestedEmulator) {
            Write-Warning "Android run skipped because '$requestedEmulator' is missing from the Flutter emulator list."
        }
        else {
            Write-Host '[skip] Android run skipped because no emulator is configured.'
        }
        exit $windowsExitCode
    }

    Write-Host "Launching Android emulator '$emulatorId'."
    $launchOutput = @(flutter emulators --launch $emulatorId)
    $launchExitCode = $LASTEXITCODE
    $launchOutput | Out-Host
    if ($launchExitCode -ne 0 -or $launchOutput -match '^\s*No emulator found that matches') {
        Write-Warning "Android run skipped because Flutter could not launch '$emulatorId'."
        exit $windowsExitCode
    }

    $androidDeviceId = $null
    $emulatorTimeout = (Get-Date).AddMinutes(3)
    while ((Get-Date) -lt $emulatorTimeout) {
        Start-Sleep -Seconds 5
        $devicesOutput = flutter devices --machine | Out-String
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "Android run skipped because Flutter could not check whether '$emulatorId' was ready."
            exit $windowsExitCode
        }

        $androidDevice = @($devicesOutput | ConvertFrom-Json) |
            Where-Object {
                $_.targetPlatform -like 'android-*' -and $_.emulator -eq $true
            } |
            Select-Object -First 1
        if ($null -ne $androidDevice) {
            $androidDeviceId = $androidDevice.id
            break
        }
        Write-Host "Waiting for Android emulator to become ready..."
    }

    if ([string]::IsNullOrWhiteSpace($androidDeviceId)) {
        Write-Warning "Android run skipped because '$emulatorId' did not become ready within 3 minutes."
        exit $windowsExitCode
    }

    Write-Host "Running the app on Android device '$androidDeviceId'."
    flutter run -d $androidDeviceId

    # Default build for easy installation with Play Protect
    # flutter build apk --release --flavor safe
}
finally {
    Pop-Location
}
