function Assert-MomentumLaunchInputs {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$EntryPoint = 'lib/main.dart',
        [switch]$Android,
        [switch]$Release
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

    $modelFolder = Join-Path $ProjectRoot 'assets/offline_voice'
    $prepareModel = 'From the repository root, run python tool/prepare_voice_model.py and retry.'
    foreach ($name in @('manifest.json', 'encoder.int8.onnx', 'decoder.int8.onnx', 'tokens.txt')) {
        $file = Get-Item -LiteralPath (Join-Path $modelFolder $name) -ErrorAction SilentlyContinue
        if ($file -isnot [IO.FileInfo] -or $file.Length -eq 0) {
            throw "Offline voice asset $name is missing or empty. $prepareModel"
        }
    }
    try {
        $manifest = Get-Content -LiteralPath (Join-Path $modelFolder 'manifest.json') -Raw | ConvertFrom-Json
    } catch {
        throw "The offline voice manifest is unreadable. $prepareModel"
    }
    foreach ($name in @('encoder.int8.onnx', 'decoder.int8.onnx', 'tokens.txt')) {
        $entry = $manifest.files.$name
        $file = Get-Item -LiteralPath (Join-Path $modelFolder $name)
        if (-not $entry -or $entry.bytes -ne $file.Length -or $entry.sha256 -notmatch '^[0-9a-f]{64}$') {
            throw "Offline voice asset $name is incomplete or its manifest entry is invalid. $prepareModel"
        }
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

Export-ModuleMember -Function Assert-MomentumLaunchInputs, Invoke-MomentumFlutter
