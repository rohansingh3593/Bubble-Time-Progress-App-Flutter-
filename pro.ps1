cd "$env:USERPROFILE\repos\Bubble-Time-Progress-App-Flutter-"

$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"

$env:Path = "$env:JAVA_HOME\bin;$env:Path"

$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\sdk"

$Keystore = "$env:USERPROFILE\Momentum-Production-Signing\momentum-production.p12"

$env:MOMENTUM_KEY_ALIAS = "momentum-production"

$BuildTools = "$env:ANDROID_HOME\build-tools\36.0.0"

java -version

flutter --version

Test-Path $Keystore

Test-Path "$BuildTools\apksigner.bat"

git branch --show-current


$SecurePassword = Read-Host "Enter production keystore password" -AsSecureString

$Credential = [PSCredential]::new(
    "momentum",
    $SecurePassword
)

$env:MOMENTUM_KEYSTORE_PASSWORD = $Credential.GetNetworkCredential().Password

$env:MOMENTUM_KEY_PASSWORD = $env:MOMENTUM_KEYSTORE_PASSWORD

Remove-Variable SecurePassword, Credential


Push-Location android

try {
    .\gradlew.bat --stop

    .\gradlew.bat :app:signingReport

    if ($LASTEXITCODE -ne 0) {
        throw "Gradle signing verification failed."
    }
}
finally {
    Pop-Location
}

Select-String -Path pubspec.yaml -Pattern "^version:"


flutter clean

if ($LASTEXITCODE -ne 0) {
    throw "Flutter clean failed."
}

flutter pub get

if ($LASTEXITCODE -ne 0) {
    throw "Dependency installation failed."
}

flutter analyze

if ($LASTEXITCODE -ne 0) {
    throw "Flutter analysis failed."
}

flutter test

if ($LASTEXITCODE -ne 0) {
    throw "Flutter tests failed."
}

flutter build apk `
    --flavor safe `
    --release `
    --target lib/main.dart

if ($LASTEXITCODE -ne 0) {
    throw "Production APK build failed."
}

Write-Host "[PASS] Production APK built successfully" `
    -ForegroundColor Green



$APK = ".\build\app\outputs\flutter-apk\app-safe-release.apk"

$ExpectedPackage = "com.example.momentum.production"
$ExpectedVersion = "1.0.0"
$ExpectedBuild = "1"

if (-not (Test-Path $APK -PathType Leaf)) {
    throw "Production APK not found."
}

# Verify APK metadata
$Badging = & "$BuildTools\aapt.exe" dump badging $APK

if ($LASTEXITCODE -ne 0) {
    throw "Unable to read APK metadata."
}

$PackageLine = $Badging |
    Where-Object { $_ -match "^package:" } |
    Select-Object -First 1

$Package = [regex]::Match(
    $PackageLine, "name='([^']+)'"
).Groups[1].Value

$VersionName = [regex]::Match(
    $PackageLine, "versionName='([^']+)'"
).Groups[1].Value

$VersionCode = [regex]::Match(
    $PackageLine, "versionCode='([^']+)'"
).Groups[1].Value

if ($Package -ne $ExpectedPackage) {
    throw "Unexpected application ID: $Package"
}

if ($VersionName -ne $ExpectedVersion) {
    throw "Unexpected version name: $VersionName"
}

if ($VersionCode -ne $ExpectedBuild) {
    throw "Unexpected version code: $VersionCode"
}

# Verify APK signature
$Signature = & "$BuildTools\apksigner.bat" `
    verify --verbose --print-certs $APK

if ($LASTEXITCODE -ne 0) {
    throw "APK signature verification failed."
}

$APKHash = [regex]::Match(
    ($Signature -join "`n"),
    'Signer #1 certificate SHA-256 digest:\s*([a-fA-F0-9]{64})'
).Groups[1].Value.ToUpperInvariant()

# Read production keystore certificate
$KeyInfo = & "$env:JAVA_HOME\bin\keytool.exe" `
    '-J-Duser.language=en' `
    -list -v `
    -keystore $Keystore `
    -storetype PKCS12 `
    -alias momentum-production `
    -storepass:env MOMENTUM_KEYSTORE_PASSWORD

if ($LASTEXITCODE -ne 0) {
    throw "Keystore verification failed."
}

$KeyHash = [regex]::Match(
    ($KeyInfo -join "`n"),
    'SHA256:\s*([a-fA-F0-9:]+)'
).Groups[1].Value.Replace(":", "").ToUpperInvariant()

if ($APKHash.Length -ne 64 -or
    $KeyHash.Length -ne 64 -or
    $APKHash -ne $KeyHash) {

    throw "Production signing certificate mismatch."
}

Write-Host "`n===== PRODUCTION APK REPORT =====" `
    -ForegroundColor Cyan

[PSCustomObject]@{
    Package       = $Package
    Version       = $VersionName
    BuildNumber   = $VersionCode
    SigningSHA256 = $APKHash
    APKSizeMB     = [math]::Round(
        (Get-Item $APK).Length / 1MB, 2
    )
    APKChecksum   = (
        Get-FileHash $APK -Algorithm SHA256
    ).Hash
    Status        = "PASSED"
} | Format-List

Write-Host "[PASS] Production APK verified" `
    -ForegroundColor Green


$ReleaseDir = "$env:USERPROFILE\Momentum-Releases\v1.0.0"

New-Item -ItemType Directory -Path $ReleaseDir -Force | Out-Null

$ReleaseAPK = Join-Path $ReleaseDir "Momentum-v1.0.0-build1.apk"

Copy-Item $APK $ReleaseAPK

$Hash = (Get-FileHash $ReleaseAPK -Algorithm SHA256).Hash

"$Hash  Momentum-v1.0.0-build1.apk" | Set-Content "$ReleaseDir\SHA256SUMS.txt"

explorer $ReleaseDir