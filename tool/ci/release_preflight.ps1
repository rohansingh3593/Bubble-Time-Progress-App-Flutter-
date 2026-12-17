$ErrorActionPreference = 'Stop'

function Invoke-Native([string]$Tool, [string[]]$Arguments) {
    # Windows PowerShell can report successful native diagnostic output as errors.
    $ErrorActionPreference = 'Continue'
    & $Tool @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Tool failed with exit code $LASTEXITCODE." }
}

$directory = Join-Path $env:RUNNER_TEMP "release-$([Guid]::NewGuid().ToString('N'))"
$platform = Get-ChildItem "$env:ANDROID_HOME/platforms" -Directory |
    Where-Object { $_.Name -match '^android-\d+$' -and (Test-Path (Join-Path $_.FullName 'android.jar')) } |
    Sort-Object { [int]$_.Name.Split('-')[-1] } -Descending | Select-Object -First 1
$tools = Get-ChildItem "$env:ANDROID_HOME/build-tools" -Directory |
    Where-Object { (Test-Path (Join-Path $_.FullName 'aapt.exe')) -and
        (Test-Path (Join-Path $_.FullName 'apksigner.bat')) } |
    Sort-Object { [version]$_.Name.Split('-')[0] } -Descending | Select-Object -First 1
$aapt = Join-Path $tools.FullName 'aapt.exe'
$apksigner = Join-Path $tools.FullName 'apksigner.bat'
$previousStorePassword = $env:MOMENTUM_KEYSTORE_PASSWORD
$previousKeyPassword = $env:MOMENTUM_KEY_PASSWORD
$env:MOMENTUM_KEYSTORE_PASSWORD = [Guid]::NewGuid().ToString('N')
$env:MOMENTUM_KEY_PASSWORD = $env:MOMENTUM_KEYSTORE_PASSWORD
New-Item -ItemType Directory -Path $directory, ci-results -Force | Out-Null
try {
    $manifest = Join-Path $directory 'AndroidManifest.xml'
    $key = Join-Path $directory 'ci.p12'
    $unsigned = Join-Path $directory 'unsigned.apk'
    $reference = Join-Path $directory 'reference.apk'
    '<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.example.momentum" android:versionCode="1" android:versionName="0.0.1"><uses-sdk android:minSdkVersion="23"/><application/></manifest>' |
        Set-Content -LiteralPath $manifest -Encoding ASCII
    Invoke-Native keytool @('-genkeypair', '-alias', 'ci', '-keyalg', 'RSA', '-keysize', '2048',
        '-validity', '1', '-dname', 'CN=Momentum CI temporary key', '-keystore', $key,
        '-storetype', 'PKCS12', '-storepass:env', 'MOMENTUM_KEYSTORE_PASSWORD')
    Invoke-Native $aapt @('package', '-M', $manifest, '-I', (Join-Path $platform.FullName 'android.jar'), '-F', $unsigned)
    Invoke-Native $apksigner @('sign', '--ks', $key, '--ks-key-alias', 'ci', '--v4-signing-enabled', 'false',
        '--ks-pass', 'env:MOMENTUM_KEYSTORE_PASSWORD', '--out', $reference, $unsigned)
    $result = & .\pro.ps1 -InstalledApk $reference -KeystorePath $key -KeyAlias ci -ReleaseRoot $directory |
        ForEach-Object {
            if ($_.PSObject.Properties['Apk']) { $_ } else { Write-Host $_ }
        }
    if (!$result) { throw 'Release script returned no APK metadata.' }
    $metadata = Invoke-Native python @('tool/ci/verify_apk.py', $result.Apk, $aapt, '--release') | ConvertFrom-Json
    if ($metadata.sha256 -ne $result.APKChecksum) { throw 'Release checksum mismatch.' }
    $metadata | Add-Member -NotePropertyName signing_certificate_sha256 -NotePropertyValue $result.SigningSHA256
    $metadata | ConvertTo-Json | Set-Content -LiteralPath ci-results/release.json -Encoding UTF8
} finally {
    $env:MOMENTUM_KEYSTORE_PASSWORD = $previousStorePassword
    $env:MOMENTUM_KEY_PASSWORD = $previousKeyPassword
    $resolved = (Resolve-Path -LiteralPath $directory).Path
    $runnerTemp = (Resolve-Path -LiteralPath $env:RUNNER_TEMP).Path
    if ((Split-Path $resolved) -eq $runnerTemp -and (Split-Path $resolved -Leaf) -match '^release-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
