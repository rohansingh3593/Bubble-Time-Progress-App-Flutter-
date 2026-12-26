function Clear-AndroidBuildOutputs {
    <#
    .SYNOPSIS
    Clears generated outputs before building an Android APK.

    .DESCRIPTION
    Removes generated Flutter and Android build files inside the project.
    Keeps test reports, local test dependencies, and voice test fixtures.

    .PARAMETER ProjectRoot
    Path to the Flutter project.

    .EXAMPLE
    Clear-AndroidBuildOutputs -ProjectRoot (Get-Location).Path
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)] [string]$ProjectRoot)

    $rootItem = Get-Item -LiteralPath $ProjectRoot -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer -or
        ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        -not (Test-Path -LiteralPath (Join-Path $rootItem.FullName 'pubspec.yaml') -PathType Leaf)) {
        throw 'Build cleanup requires a Flutter project directory.'
    }
    $root = $rootItem.FullName
    $prefix = $root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar

    foreach ($relativePath in @('build', '.dart_tool', 'android', 'android\app')) {
        $directory = Join-Path $root $relativePath
        if (Test-Path -LiteralPath $directory) {
            $item = Get-Item -LiteralPath $directory -Force -ErrorAction Stop
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Cannot clean through a linked directory: $directory"
            }
        }
    }

    $targets = @(
        $buildDirectory = Join-Path $root 'build'
        if (Test-Path -LiteralPath $buildDirectory -PathType Container) {
            Get-ChildItem -LiteralPath $buildDirectory -Force -ErrorAction Stop |
                Where-Object { $_.Name -notin @('test-runs', 'test-dependencies') } |
                Select-Object -ExpandProperty FullName
        }

        foreach ($relativePath in @(
            '.dart_tool\flutter_build'
            '.dart_tool\hooks_runner'
            'android\.gradle'
            'android\.kotlin'
            'android\build'
            'android\app\build'
            'android\app\.cxx'
        )) {
            $path = Join-Path $root $relativePath
            if (Test-Path -LiteralPath $path) { $path }
        }
    )

    $resolvedTargets = foreach ($target in $targets) {
        $item = Get-Item -LiteralPath $target -Force -ErrorAction Stop
        $resolved = (Resolve-Path -LiteralPath $target -ErrorAction Stop).ProviderPath
        if (-not $resolved.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Cannot clean unsafe build output path: $target"
        }
        $resolved
    }

    # Windows PowerShell can follow nested junctions during recursive removal.
    foreach ($target in $resolvedTargets) {
        $pending = [System.Collections.Generic.Stack[string]]::new()
        if (Test-Path -LiteralPath $target -PathType Container) { $pending.Push($target) }
        while ($pending.Count -gt 0) {
            foreach ($child in Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction Stop) {
                if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                    throw "Cannot clean through a linked build output: $($child.FullName)"
                }
                if ($child.PSIsContainer) { $pending.Push($child.FullName) }
            }
        }
    }

    foreach ($target in $resolvedTargets) {
        if ($PSCmdlet.ShouldProcess($target, 'Remove generated Flutter build output')) {
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop
        }
    }
}

function Publish-MomentumLocalApk {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$ProjectRoot,
        [Parameter(Mandatory)] [string]$ApkPath
    )

    $apk = Get-Item -LiteralPath $ApkPath -ErrorAction Stop
    if ($apk.PSIsContainer -or $apk.Extension -ne '.apk' -or $apk.Length -le 0) {
        throw "Expected a nonempty APK: $ApkPath"
    }

    $directory = Join-Path $ProjectRoot 'artifacts\apk'
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    $destination = Join-Path $directory $apk.Name
    $staged = Join-Path $directory ".$($apk.Name).$([guid]::NewGuid().ToString('N')).tmp"

    try {
        # Publish only after the full copy has reached the destination directory.
        [IO.File]::Copy($apk.FullName, $staged)
        try {
            [IO.File]::Move($staged, $destination)
        }
        catch [IO.IOException] {
            if (-not [IO.File]::Exists($destination)) { throw }
            [IO.File]::Replace($staged, $destination, [NullString]::Value, $true)
        }
    }
    finally {
        if ([IO.File]::Exists($staged)) {
            Remove-Item -LiteralPath $staged -Force -ErrorAction SilentlyContinue
        }
    }

    return $destination
}

Export-ModuleMember -Function Clear-AndroidBuildOutputs, Publish-MomentumLocalApk
