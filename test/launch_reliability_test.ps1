$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module -Name (Join-Path $root 'script/LaunchChecks.psm1')

function Assert-Failure([scriptblock]$Action, [string]$Expected) {
    try { & $Action }
    catch {
        if ($_.Exception.Message -like "*$Expected*") { return }
        throw
    }
    throw "Expected launch failure containing '$Expected'."
}

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixture = Join-Path $tempRoot ('momentum-launch-test-' + [guid]::NewGuid().ToString('N'))
$previousPath = $env:Path
$previousJava = $env:FLUTTER_JDK_DIR
$previousSigning = $env:MOMENTUM_KEYSTORE_PATH
$previousLibraries = $env:MOMENTUM_MAGIC_ANDROID_LIBS
try {
    $assets = Join-Path $fixture 'assets/offline_voice'
    New-Item -ItemType Directory -Path $assets, (Join-Path $fixture 'lib') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $fixture 'pubspec.yaml') -Value 'name: fixture'
    Set-Content -LiteralPath (Join-Path $fixture 'lib/main.dart') -Value 'void main() {}'

    $env:Path = "$env:SystemRoot\System32"
    Assert-Failure { Assert-MomentumLaunchInputs $fixture } 'Flutter was not found'
    Set-Content -LiteralPath (Join-Path $fixture 'flutter.cmd') -Value '@exit /b 23'
    $env:Path = "$fixture;$env:Path"
    Assert-Failure { Assert-MomentumLaunchInputs $fixture '../main.dart' } 'entry point is missing or invalid'
    Assert-Failure { Assert-MomentumLaunchInputs $fixture } 'manifest.json is missing or empty'
    Assert-MomentumLaunchInputs $fixture -SkipVoiceModel
    Assert-Failure { Initialize-MomentumFlutterPackages $fixture -SkipPubGet } 'Flutter packages are missing'

    $files = @{}
    foreach ($name in @('encoder.int8.onnx', 'decoder.int8.onnx', 'tokens.txt')) {
        $path = Join-Path $assets $name
        Set-Content -LiteralPath $path -Value 'fixture'
        $files[$name] = @{ bytes = (Get-Item -LiteralPath $path).Length; sha256 = 'a' * 64 }
    }
    $manifest = Join-Path $assets 'manifest.json'
    Set-Content -LiteralPath $manifest -Value '{invalid'
    Assert-Failure { Assert-MomentumLaunchInputs $fixture } 'manifest is unreadable'
    Set-Content -LiteralPath $manifest -Value (@{files = $files} | ConvertTo-Json -Depth 4)
    Assert-MomentumLaunchInputs $fixture

    # Simulate a clean that removed a model file and the test audio sample.
    $modelFile = Join-Path $assets 'encoder.int8.onnx'
    Move-Item -LiteralPath $modelFile -Destination (Join-Path $fixture 'encoder.fixture')
    $fixtureTool = Join-Path $fixture 'tool'
    $fixtureVoiceCache = Join-Path $fixture '.dart_tool/voice_model'
    New-Item -ItemType Directory -Path $fixtureTool, $fixtureVoiceCache | Out-Null
    Set-Content -LiteralPath (Join-Path $fixtureTool 'prepare_voice_model.py') -Value '# Fixture'
    Set-Content -LiteralPath (Join-Path $fixture 'python.cmd') -Value @'
@echo off
if "%~1"=="--version" exit /b 0
copy /y "%~dp0encoder.fixture" "%~dp0assets\offline_voice\encoder.int8.onnx" >nul
echo sample>"%~dp0.dart_tool\voice_model\sample.pcm"
'@
    Initialize-MomentumVoiceModel $fixture -IncludeSample
    if (-not (Test-Path -LiteralPath $modelFile) -or
        -not (Test-Path -LiteralPath (Join-Path $fixtureVoiceCache 'sample.pcm'))) {
        throw 'The launcher did not restore the missing voice assets.'
    }
    Set-Content -LiteralPath (Join-Path $fixture 'python.cmd') -Value @'
@if "%~1"=="--version" exit /b 0
@exit /b 23
'@
    Initialize-MomentumVoiceModel $fixture -IncludeSample
    Remove-Item -LiteralPath (Join-Path $fixtureVoiceCache 'sample.pcm')
    Assert-Failure { Initialize-MomentumVoiceModel $fixture -IncludeSample } 'model preparation failed (exit 23)'

    $env:FLUTTER_JDK_DIR = Join-Path $fixture 'missing-jdk'
    Assert-Failure { Assert-MomentumLaunchInputs $fixture -Android } 'FLUTTER_JDK_DIR does not point to a JDK'
    $env:FLUTTER_JDK_DIR = $previousJava
    $env:MOMENTUM_KEYSTORE_PATH = $null
    Assert-Failure { Assert-MomentumLaunchInputs $fixture -Release } 'MOMENTUM_KEYSTORE_PATH is required'
    Assert-Failure { Invoke-MomentumFlutter @('pub', 'get') 'Flutter dependency restore' 'Check package access.' } 'Flutter dependency restore failed (exit 23)'
    Assert-Failure { Invoke-MomentumFlutter @('build', 'apk') 'Safe debug APK build' 'Check the SDK.' } 'Safe debug APK build failed (exit 23)'

    $qaHelper = Join-Path $fixture 'android_common.ps1'
    $qaLauncher = Join-Path $fixture 'run_android.ps1'
    Copy-Item -LiteralPath (Join-Path $root 'local_testing/scripts/android_common.ps1') -Destination $qaHelper
    Set-Content -LiteralPath $qaLauncher -Value @'
param([switch]$Rebuild, [switch]$Headless, [switch]$CaptureOnly, [switch]$LocalWeb)
[pscustomobject]@{ Rebuild = $Rebuild.IsPresent; Headless = $Headless.IsPresent; CaptureOnly = $CaptureOnly.IsPresent; LocalWeb = $LocalWeb.IsPresent }
'@
    $launch = & $qaHelper -Rebuild -Headless
    if (-not $launch.Rebuild -or -not $launch.Headless -or $launch.CaptureOnly -or $launch.LocalWeb) {
        throw 'Direct Android helper invocation failed to forward the build and launch switches.'
    }
    $capture = & $qaHelper -CaptureOnly
    if (-not $capture.CaptureOnly -or $capture.Rebuild -or $capture.Headless -or $capture.LocalWeb) {
        throw 'Direct Android helper invocation failed to forward capture-only mode.'
    }
    $localWeb = & $qaHelper -LocalWeb
    if (-not $localWeb.LocalWeb -or $localWeb.Rebuild -or $localWeb.Headless -or $localWeb.CaptureOnly) {
        throw 'Direct Android helper invocation failed to forward Local Web mode.'
    }
    $loaded = . $qaHelper
    if ($null -ne $loaded -or -not (Get-Command Initialize-AndroidTools -CommandType Function -ErrorAction SilentlyContinue)) {
        throw 'Dot-sourcing the Android helper must load functions without starting the launcher.'
    }
    Set-Content -LiteralPath $qaLauncher -Value "throw 'Injected QA launcher failure.'"
    Assert-Failure { & $qaHelper } 'Injected QA launcher failure'

    $readme = Get-Content -LiteralPath (Join-Path $root 'README.md') -Raw
    foreach ($match in [regex]::Matches($readme, '[.]([/\\][\w./\\-]+\.ps1)')) {
        $path = Join-Path $root $match.Groups[1].Value.TrimStart('/', '\')
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "README references a missing script: $($match.Value)"
        }
    }
    Write-Output 'Launch fault injection passed.'
}
finally {
    $env:Path = $previousPath
    $env:FLUTTER_JDK_DIR = $previousJava
    $env:MOMENTUM_KEYSTORE_PATH = $previousSigning
    $env:MOMENTUM_MAGIC_ANDROID_LIBS = $previousLibraries
    $resolved = [IO.Path]::GetFullPath($fixture)
    if ((Split-Path -Parent $resolved).TrimEnd('\') -eq $tempRoot.TrimEnd('\') -and
        (Split-Path -Leaf $resolved) -like 'momentum-launch-test-*') {
        Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Expected failures from the mock Flutter command leave LASTEXITCODE nonzero.
exit 0
