$ErrorActionPreference = 'Stop'

function Invoke-Native([string]$Tool, [string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    & $Tool @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Tool failed with exit code $LASTEXITCODE." }
}

$directory = Join-Path $env:RUNNER_TEMP "release-$([Guid]::NewGuid().ToString('N'))"
$tools = Get-ChildItem "$env:ANDROID_HOME/build-tools" -Directory |
    Where-Object { (Test-Path (Join-Path $_.FullName 'aapt.exe')) -and
        (Test-Path (Join-Path $_.FullName 'apksigner.bat')) } |
    Sort-Object { [version]$_.Name.Split('-')[0] } -Descending | Select-Object -First 1
if (!$tools) { throw 'Android SDK Build Tools are required.' }
$aapt = Join-Path $tools.FullName 'aapt.exe'
$apksigner = Join-Path $tools.FullName 'apksigner.bat'
New-Item -ItemType Directory -Path $directory, ci-results -Force | Out-Null

$password = [Guid]::NewGuid().ToString('N')
$key = Join-Path $directory 'ci.p12'
$certificate = Join-Path $directory 'ci.der'
$credentials = @{
    MOMENTUM_UPGRADE_KEYSTORE_PATH = $key
    MOMENTUM_UPGRADE_KEYSTORE_TYPE = 'PKCS12'
    MOMENTUM_UPGRADE_KEY_ALIAS = 'ci'
    MOMENTUM_UPGRADE_KEYSTORE_PASSWORD = $password
    MOMENTUM_UPGRADE_KEY_PASSWORD = $password
}
$previous = @{}
try {
    foreach ($entry in $credentials.GetEnumerator()) {
        $previous[$entry.Key] = [Environment]::GetEnvironmentVariable($entry.Key, 'Process')
        [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
    }
    Invoke-Native keytool @('-genkeypair', '-alias', 'ci', '-keyalg', 'RSA', '-keysize', '2048',
        '-validity', '7', '-dname', 'CN=Momentum disposable QA', '-keystore', $key,
        '-storetype', 'PKCS12', '-storepass:env', 'MOMENTUM_UPGRADE_KEYSTORE_PASSWORD')
    Invoke-Native keytool @('-exportcert', '-alias', 'ci', '-keystore', $key, '-file', $certificate,
        '-storepass:env', 'MOMENTUM_UPGRADE_KEYSTORE_PASSWORD')
    $signer = (Get-FileHash -LiteralPath $certificate -Algorithm SHA256).Hash
    Invoke-Native flutter @('build', 'apk', '--release', '--flavor', 'upgrade',
        '--build-name', '0.0.1', '--build-number', '2')
    Invoke-Native git @('diff', '--exit-code', '--', 'pubspec.lock')
    $apk = 'build/app/outputs/flutter-apk/app-upgrade-release.apk'
    Invoke-Native python @('tool/ci/verify_apk.py', $apk, $aapt, '--upgrade',
        '--build-name', '0.0.1', '--build-number', '2', '--apksigner', $apksigner,
        '--signer-sha256', $signer) | Set-Content -LiteralPath ci-results/release.json -Encoding UTF8
} finally {
    foreach ($entry in $previous.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
    }
    $resolved = (Resolve-Path -LiteralPath $directory).Path
    $runnerTemp = (Resolve-Path -LiteralPath $env:RUNNER_TEMP).Path
    if ((Split-Path $resolved) -eq $runnerTemp -and (Split-Path $resolved -Leaf) -match '^release-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
