[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$InstalledApk,
    [Parameter(Mandatory)] [string]$KeystorePath,
    [Parameter(Mandatory)] [string]$KeyAlias,
    [ValidateSet('PKCS12', 'JKS')] [string]$KeystoreType = 'PKCS12',
    [string]$BuildName,
    [Nullable[int]]$BuildNumber,
    [string]$ReleaseRoot = (Join-Path $env:USERPROFILE 'Momentum-Releases')
)

$ErrorActionPreference = 'Stop'

function Invoke-Checked {
    param([string]$Tool, [string[]]$Arguments)
    $command = Get-Command $Tool -ErrorAction Stop
    # Windows PowerShell reports native stderr as errors even for successful commands.
    $ErrorActionPreference = 'Continue'
    & $command @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Tool exited with code $LASTEXITCODE."
    }
}

function Get-ApkMetadata {
    param([string]$Path)
    $packageLine = Invoke-Checked $aapt @('dump', 'badging', $Path) |
        Where-Object { $_ -match '^package:' } | Select-Object -First 1
    if ($packageLine -notmatch "^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'") {
        throw "Could not read package and version metadata from $Path."
    }
    [pscustomobject]@{ Package = $Matches[1]; Build = [int]$Matches[2]; Version = $Matches[3] }
}

function Get-ApkSigner {
    param([string]$Path)
    $output = Invoke-Checked $apkSigner @('verify', '--print-certs', $Path)
    $digests = [regex]::Matches(($output -join "`n"), 'Signer #\d+ certificate SHA-256 digest:\s*([a-fA-F0-9]{64})')
    if ($digests.Count -ne 1) { throw "Expected one signer for $Path." }
    $digests[0].Groups[1].Value.ToUpperInvariant()
}

$installedPath = (Get-Item -LiteralPath $InstalledApk).FullName
$resolvedKey = (Get-Item -LiteralPath $KeystorePath).FullName
$releasePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReleaseRoot)
$sdkRoot = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } elseif ($env:ANDROID_SDK_ROOT) {
    $env:ANDROID_SDK_ROOT
} else { Join-Path $env:LOCALAPPDATA 'Android/sdk' }

$toolsDirectory = Get-ChildItem -LiteralPath (Join-Path $sdkRoot 'build-tools') -Directory |
    Where-Object { (Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName 'aapt.exe')) } |
    Sort-Object { [version]$_.Name.Split('-')[0] } -Descending | Select-Object -First 1
if (!$toolsDirectory) { throw 'Android SDK build-tools with aapt and apksigner are required.' }
$aapt = Join-Path $toolsDirectory.FullName 'aapt.exe'
$apkSigner = Join-Path $toolsDirectory.FullName 'apksigner.bat'
$keytool = if ($env:JAVA_HOME) { Join-Path $env:JAVA_HOME 'bin/keytool.exe' } else { 'keytool' }

Push-Location $PSScriptRoot
$previous = @{}
try {
    $versionLine = Select-String -LiteralPath 'pubspec.yaml' -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)\+([0-9]+)\s*$' |
        Select-Object -First 1
    if (!$versionLine) { throw 'pubspec.yaml must declare an Android version and build number.' }
    if (!$BuildName) { $BuildName = $versionLine.Matches[0].Groups[1].Value }
    if ($null -eq $BuildNumber) { $BuildNumber = [int]$versionLine.Matches[0].Groups[2].Value }
    if ($BuildName -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$' -or
        $BuildNumber -lt 1 -or $BuildNumber -gt 2100000000) {
        throw 'Supply a valid Android build name and a build number between 1 and 2100000000.'
    }

    $expectedPackage = 'com.example.momentum'
    $installed = Get-ApkMetadata $installedPath
    if ($installed.Package -ne $expectedPackage) {
        throw "The reference APK must be the installed Momentum package ($expectedPackage)."
    }
    if ($BuildNumber -le $installed.Build) {
        throw "Build number $BuildNumber must exceed the installed version code $($installed.Build)."
    }
    $installedSigner = Get-ApkSigner $installedPath

    $credentials = @{
        MOMENTUM_KEYSTORE_PATH = $resolvedKey
        MOMENTUM_KEYSTORE_TYPE = $KeystoreType
        MOMENTUM_KEY_ALIAS = $KeyAlias
        MOMENTUM_KEYSTORE_PASSWORD = $env:MOMENTUM_KEYSTORE_PASSWORD
        MOMENTUM_KEY_PASSWORD = $env:MOMENTUM_KEY_PASSWORD
    }
    if (!$credentials.MOMENTUM_KEYSTORE_PASSWORD) {
        $password = Read-Host 'Enter the existing app signing keystore password' -AsSecureString
        $credentials.MOMENTUM_KEYSTORE_PASSWORD = [System.Net.NetworkCredential]::new('', $password).Password
    }
    if (!$credentials.MOMENTUM_KEY_PASSWORD) {
        $credentials.MOMENTUM_KEY_PASSWORD = $credentials.MOMENTUM_KEYSTORE_PASSWORD
    }
    foreach ($entry in $credentials.GetEnumerator()) {
        $previous[$entry.Key] = [Environment]::GetEnvironmentVariable($entry.Key, 'Process')
        [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
    }
    $keyInfo = Invoke-Checked $keytool @('-J-Duser.language=en', '-list', '-v',
        '-keystore', $resolvedKey, '-storetype', $KeystoreType, '-alias', $KeyAlias,
        '-storepass:env', 'MOMENTUM_KEYSTORE_PASSWORD')
    $keyHash = [regex]::Match(($keyInfo -join "`n"), 'SHA256:\s*([a-fA-F0-9:]+)').Groups[1].Value.Replace(':', '')
    if ($keyHash -ne $installedSigner) {
        throw 'The signing key must match the installed APK certificate for an in-place update.'
    }

    Invoke-Checked flutter @('pub', 'get')
    Invoke-Checked flutter @('analyze')
    Invoke-Checked flutter @('test')
    Invoke-Checked flutter @('build', 'apk', '--flavor', 'safe', '--release',
        '--target', 'lib/main.dart', '--build-name', $BuildName, '--build-number', "$BuildNumber")

    $apk = (Get-Item -LiteralPath 'build/app/outputs/flutter-apk/app-safe-release.apk').FullName
    $metadata = Get-ApkMetadata $apk
    if ($metadata.Package -ne $expectedPackage -or $metadata.Build -ne $BuildNumber -or $metadata.Version -ne $BuildName) {
        throw 'The APK package or version metadata differs from the requested release.'
    }
    if ((Get-ApkSigner $apk) -ne $installedSigner) {
        throw 'The APK certificate differs from the installed APK certificate.'
    }

    $releaseDir = Join-Path $releasePath "v$BuildName-build$BuildNumber"
    New-Item -ItemType Directory -Path $releaseDir -Force | Out-Null
    $fileName = "Momentum-v$BuildName-build$BuildNumber.apk"
    $releaseApk = Join-Path $releaseDir $fileName
    $checksum = (Get-FileHash -LiteralPath $apk -Algorithm SHA256).Hash
    if (Test-Path -LiteralPath $releaseApk) {
        if ((Get-FileHash -LiteralPath $releaseApk -Algorithm SHA256).Hash -ne $checksum) {
            throw "A different APK already exists at $releaseApk."
        }
    } else {
        Copy-Item -LiteralPath $apk -Destination $releaseApk
    }
    "$checksum  $fileName" | Set-Content -LiteralPath (Join-Path $releaseDir 'SHA256SUMS.txt') -Encoding ASCII
    [pscustomobject]@{
        Apk = $releaseApk
        Package = $metadata.Package
        Version = $metadata.Version
        BuildNumber = $metadata.Build
        SigningSHA256 = $installedSigner
        APKChecksum = $checksum
    }
} finally {
    foreach ($entry in $previous.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
    }
    Pop-Location
}
