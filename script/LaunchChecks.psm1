function Assert-MomentumLaunchInputs {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$EntryPoint = 'lib/main.dart',
        [switch]$Android,
        [switch]$Release,
        [switch]$SkipVoiceModel
    )

    if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
        throw 'Flutter was not found. Add the Flutter SDK bin directory to PATH and rerun.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $ProjectRoot 'pubspec.yaml') -PathType Leaf)) {
        throw 'The Flutter project is incomplete. Run the launcher from a complete checkout.'
    }
    if ([IO.Path]::IsPathRooted($EntryPoint) -or $EntryPoint -match '(^|[/\\])\.\.($|[/\\])' -or
        -not (Test-Path -LiteralPath (Join-Path $ProjectRoot $EntryPoint) -PathType Leaf)) {
        throw 'The Flutter entry point is missing or invalid. Select a Dart file inside this checkout.'
    }

    if ($Android) {
        foreach ($name in @('FLUTTER_JDK_DIR', 'JAVA_HOME')) {
            $value = [Environment]::GetEnvironmentVariable($name)
            if ($value -and -not (Test-Path -LiteralPath (Join-Path $value 'bin/java.exe') -PathType Leaf)) {
                throw "$name does not point to a JDK. Correct it or clear the override and rerun."
            }
        }
        if ($env:MOMENTUM_MAGIC_ANDROID_LIBS) {
            $libraries = Get-ChildItem -LiteralPath $env:MOMENTUM_MAGIC_ANDROID_LIBS -Directory -ErrorAction SilentlyContinue |
                Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'libmomentum_magic_llm.so') -PathType Leaf }
            if (-not $libraries) {
                throw 'MOMENTUM_MAGIC_ANDROID_LIBS must contain ABI directories with libmomentum_magic_llm.so. Correct the path or clear it to build without local generation.'
            }
        }
    }
    if ($Release) {
        foreach ($name in @('MOMENTUM_KEYSTORE_PATH', 'MOMENTUM_KEYSTORE_PASSWORD',
                'MOMENTUM_KEY_ALIAS', 'MOMENTUM_KEY_PASSWORD')) {
            if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name))) {
                throw "$name is required for a signed release build. Configure the existing release signing identity and retry."
            }
        }
        if (-not (Test-Path -LiteralPath $env:MOMENTUM_KEYSTORE_PATH -PathType Leaf)) {
            throw 'The release keystore could not be found. Check MOMENTUM_KEYSTORE_PATH and retry.'
        }
    }
    if (-not $SkipVoiceModel) {
        Initialize-MomentumVoiceModel -ProjectRoot $ProjectRoot
    }
}

function Initialize-MomentumVoiceModel {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [switch]$IncludeSample
    )

    $modelFolder = Join-Path $ProjectRoot 'assets/offline_voice'
    $manifestPath = Join-Path $modelFolder 'manifest.json'
    $manifestFile = Get-Item -LiteralPath $manifestPath -ErrorAction SilentlyContinue
    if ($manifestFile -isnot [IO.FileInfo] -or $manifestFile.Length -eq 0) {
        throw 'Offline voice asset manifest.json is missing or empty. Restore the tracked manifest from the checkout.'
    }
    try {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw 'The offline voice manifest is unreadable. Restore the tracked manifest from the checkout.'
    }

    $modelFiles = @('encoder.int8.onnx', 'decoder.int8.onnx', 'tokens.txt')
    foreach ($name in $modelFiles) {
        $entry = $manifest.files.$name
        if (-not $entry -or $entry.bytes -le 0 -or $entry.sha256 -notmatch '^[0-9a-f]{64}$') {
            throw "The offline voice manifest entry for $name is invalid. Restore the tracked manifest from the checkout."
        }
    }
    $missingAssets = {
        foreach ($name in $modelFiles) {
            $file = Get-Item -LiteralPath (Join-Path $modelFolder $name) -ErrorAction SilentlyContinue
            if ($file -isnot [IO.FileInfo] -or $file.Length -ne $manifest.files.$name.bytes) { $name }
        }
        if ($IncludeSample) {
            $sample = Get-Item -LiteralPath (Join-Path $ProjectRoot '.dart_tool/voice_model/sample.pcm') -ErrorAction SilentlyContinue
            if ($sample -isnot [IO.FileInfo] -or $sample.Length -eq 0) { 'sample.pcm' }
        }
    }
    $missing = @(& $missingAssets)
    if ($missing.Count -eq 0) { return }

    $prepare = Join-Path $ProjectRoot 'tool/prepare_voice_model.py'
    if (-not (Test-Path -LiteralPath $prepare -PathType Leaf)) {
        throw 'The offline voice model preparation script is missing. Run from a complete checkout.'
    }
    $ErrorActionPreference = 'Continue'
    if (Test-Path Variable:PSNativeCommandUseErrorActionPreference) {
        $PSNativeCommandUseErrorActionPreference = $false
    }
    foreach ($command in @('python', 'python3', 'py')) {
        $python = Get-Command $command -ErrorAction SilentlyContinue
        if (-not $python) { continue }
        $prefix = if ($command -eq 'py') { @('-3') }
        & $python @prefix --version *> $null
        if ($LASTEXITCODE -ne 0) { continue }

        Write-Host "[run] restoring offline voice assets ($($missing -join ', '))"
        & $python @prefix $prepare | ForEach-Object { Write-Host $_ }
        if ($LASTEXITCODE -ne 0) {
            throw "Offline voice model preparation failed (exit $LASTEXITCODE). Check the output, then rerun the launcher."
        }
        $missing = @(& $missingAssets)
        if ($missing.Count -gt 0) {
            throw "Offline voice preparation did not restore $($missing -join ', '). Run python tool/prepare_voice_model.py from the repository root and retry."
        }
        return
    }
    throw 'Python 3 is required to restore the offline voice model. Install Python 3 or enable the Python launcher and retry.'
}

function Initialize-MomentumFlutterPackages {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [switch]$SkipPubGet
    )

    if ($SkipPubGet) {
        if (-not (Test-Path -LiteralPath (Join-Path $ProjectRoot '.dart_tool/package_config.json') -PathType Leaf)) {
            throw 'Flutter packages are missing. Rerun without -SkipPubGet to restore them.'
        }
        return
    }
    Push-Location -LiteralPath $ProjectRoot
    try {
        Write-Host '[run] fetching Flutter packages'
        Invoke-MomentumFlutter -Arguments @('--no-version-check', '--suppress-analytics', 'pub', 'get') `
            -Stage 'Flutter dependency restore' -Recovery 'Check package access and retry.'
    } finally {
        Pop-Location
    }
}

function Invoke-MomentumFlutter {
    param(
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][string]$Stage,
        [Parameter(Mandatory)][string]$Recovery
    )

    $ErrorActionPreference = 'Continue'
    if (Test-Path Variable:PSNativeCommandUseErrorActionPreference) {
        $PSNativeCommandUseErrorActionPreference = $false
    }
    & flutter @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Stage failed (exit $LASTEXITCODE). $Recovery"
    }
}

function Start-MomentumLocalWeb {
    param([Parameter(Mandatory)][ValidatePattern('^emulator-[0-9]+$')][string]$Serial)

    # This is a Windows desktop convenience. Never block Flutter or a CI job
    # waiting for the user to start a sharing session.
    if ($env:OS -ne 'Windows_NT' -or $env:CI -eq 'true' -or
        $env:MOMENTUM_LOCAL_WEB_AUTO_OPEN -eq '0') { return }
    try {
        $helper = Join-Path $PSScriptRoot 'local_web_emulator.ps1'
        $shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        Start-Process -FilePath $shell -WindowStyle Minimized -ErrorAction Stop `
            -ArgumentList @('-NoLogo', '-NoProfile', '-NonInteractive', '-File',
                ('"{0}"' -f $helper), '-Watch', '-Serial', $Serial)
        Write-Host "Local Web will watch $Serial for a Start tap. If no browser opens, double-click Local-Web.cmd."
    }
    catch {
        Write-Warning "Could not start Local Web automatically. Double-click Local-Web.cmd. $($_.Exception.Message)"
    }
}

Export-ModuleMember -Function Assert-MomentumLaunchInputs, Initialize-MomentumVoiceModel,
    Initialize-MomentumFlutterPackages, Invoke-MomentumFlutter, Start-MomentumLocalWeb
