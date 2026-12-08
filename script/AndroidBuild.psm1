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
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$ProjectRoot)

    $root = (Resolve-Path -LiteralPath $ProjectRoot -ErrorAction Stop).ProviderPath
    $prefix = $root.TrimEnd('\') + '\'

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

    foreach ($target in $resolvedTargets) {
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop
    }

    Write-Host '[OK] Cleared Android and Flutter build outputs.' -ForegroundColor Green
}

Export-ModuleMember -Function Clear-AndroidBuildOutputs
