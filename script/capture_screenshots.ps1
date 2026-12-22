<#
.SYNOPSIS
Captures Momentum reference screens and generates a local HTML gallery.

.DESCRIPTION
Run the examples from the repository root. Uses Flutter widget tests with synthetic data
and local fonts, then calls the Python gallery generator. With no options it
captures every palette in light and dark mode under screenshots/phone/<timestamp>.

.PARAMETER Theme
Capture mode. Accepts light, dark, or both. Defaults to both.

.PARAMETER Palette
Palette key, display name, or all. Defaults to all. Accepts a positional value and has
the alias ThemeName.

.PARAMETER OutputDirectory
Capture or inventory directory. Relative paths resolve from the repository root. Supply
a new directory for a fresh capture or an existing one with -Resume or -InventoryOnly.

.PARAMETER FontDirectory
Folder containing TTF files. By default it uses the Momentum font cache when available,
then the Windows Fonts folder.

.PARAMETER Screen
A screen ID or a comma-separated list of screen IDs, such as 00-app-shell,01-dashboard.
Omit it to capture all reference screens.

.PARAMETER Resume
Reuses an output directory and skips palette and theme combinations with a manifest.

.PARAMETER InventoryOnly
Regenerates the inventory for the supplied -OutputDirectory from existing manifests or
images. Requires Python 3.

.EXAMPLE
.\script\capture_screenshots.ps1

.EXAMPLE
.\script\capture_screenshots.ps1 -Palette oceanTeal -Theme dark -Screen 01-dashboard

.EXAMPLE
.\script\capture_screenshots.ps1 -FontDirectory 'C:\MomentumFonts' -Theme light
Replace C:\MomentumFonts with an existing Inter font cache directory.

.EXAMPLE
.\script\capture_screenshots.ps1 -OutputDirectory .\screenshots\phone\review -Resume

.EXAMPLE
.\script\capture_screenshots.ps1 -OutputDirectory .\screenshots\phone\review -InventoryOnly

.NOTES
Restores Flutter packages when the package configuration is missing. See docs/SCREENSHOTS.md for font setup and the
screen inventory. Capture output includes PNGs, manifests, index.html, and
screenshot-inventory.md.
#>

[CmdletBinding()]
param(
    [ValidateSet('light', 'dark', 'both')][string]$Theme = 'both',
    [Parameter(Position = 0)]
    [Alias('ThemeName')]
    [string]$Palette = 'all',
    [string]$OutputDirectory = '',
    [string]$FontDirectory,
    [string]$Screen = '',
    [switch]$Resume,
    [switch]$InventoryOnly
)
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Push-Location -LiteralPath $projectRoot
try {
    $availablePalettes = [ordered]@{
        forestGlow   = 'Forest Glow'
        emeraldGrey  = 'Emerald Grey'
        oceanTeal    = 'Ocean Teal'
        royalFocus   = 'Royal Focus'
        purpleHaze   = 'Purple Haze'
        roseBlush    = 'Rose Blush'
        sunsetOrange = 'Sunset Orange'
        minimalCream = 'Minimal Cream'
        arcticBlue   = 'Arctic Blue'
        oliveLuxe    = 'Olive Luxe'
        mochaEarth   = 'Mocha Earth'
        midnightNavy = 'Midnight Navy'
    }
    if ($Palette -ne 'all') {
        $matchedPalette = $availablePalettes.Keys |
            Where-Object { $_ -ieq $Palette } |
            Select-Object -First 1
        if (!$matchedPalette) {
            $matchedPalette = $availablePalettes.GetEnumerator() |
                Where-Object { $_.Value -ieq $Palette } |
                Select-Object -ExpandProperty Key -First 1
        }
        if (!$matchedPalette) {
            $available = @($availablePalettes.GetEnumerator() | ForEach-Object {
                "$($_.Value) ($($_.Key))"
            }) -join ', '
            throw "Unknown theme/palette '$Palette'. Choose one of: $available. Use 'all' to capture every palette."
        }
        $Palette = $matchedPalette
    }

    if (!$OutputDirectory) {
        if ($InventoryOnly) {
            throw 'Supply -OutputDirectory when using -InventoryOnly.'
        }
        $OutputDirectory = Join-Path $projectRoot ('screenshots\phone\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    }
    $OutputDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)

    if ($InventoryOnly) {
        if (!(Test-Path -LiteralPath $OutputDirectory -PathType Container)) {
            throw "Screenshot directory not found: $OutputDirectory"
        }
        if (!(Get-Command python -ErrorAction SilentlyContinue)) {
            throw 'Python 3 must be on PATH to build the screenshot inventory.'
        }
        $registryDirectory = $OutputDirectory
        $manifests = Get-ChildItem -LiteralPath $OutputDirectory -Filter 'manifest.json' -File -Recurse
        if ($manifests.Count -gt 0) {
            $registryDirectory = Split-Path -Parent $OutputDirectory
        }
        $registryPath = Join-Path $registryDirectory '.screenshot-inventory-index.json'
        & python tool/build_screenshot_gallery.py $OutputDirectory --inventory-only --registry $registryPath
        if ($LASTEXITCODE -ne 0) { throw 'Screenshot inventory generation failed.' }
        Write-Host "Inventory: $OutputDirectory\screenshot-inventory.md"
        return
    }

    if (!(Get-Command flutter -ErrorAction SilentlyContinue)) { throw 'Flutter must be on PATH.' }
    if (!(Get-Command python -ErrorAction SilentlyContinue)) { throw 'Python 3 must be on PATH for the gallery.' }
    if ($PSBoundParameters.ContainsKey('FontDirectory')) {
        if ([string]::IsNullOrWhiteSpace($FontDirectory) -or
            -not (Test-Path -LiteralPath $FontDirectory -PathType Container) -or
            -not (Get-ChildItem -LiteralPath $FontDirectory -Filter '*.ttf' -File | Select-Object -First 1)) {
            throw "No TTF fonts found in the supplied -FontDirectory '$FontDirectory'."
        }
    } else {
        $fontDirectories = @(
            if ($env:APPDATA) { Join-Path $env:APPDATA 'com.example\Momentum' }
            if ($env:windir) { Join-Path $env:windir 'Fonts' }
        )
        $FontDirectory = $fontDirectories | Where-Object {
            (Test-Path -LiteralPath $_ -PathType Container) -and
                (Get-ChildItem -LiteralPath $_ -Filter '*.ttf' -File | Select-Object -First 1)
        } | Select-Object -First 1
        if (-not $FontDirectory) {
            Write-Warning 'No local TTF fonts found. Supply -FontDirectory pointing to a folder containing .ttf files.'
            exit 2
        }
    }
    $FontDirectory = (Get-Item -LiteralPath $FontDirectory).FullName

    # Never clear an existing folder or overwrite a completed capture variant.
    if (Test-Path -LiteralPath $OutputDirectory) {
        if (!$Resume) { throw "Choose a new output directory or use -Resume: $OutputDirectory already exists." }
    } else {
        New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
    }
    $capturePalettes = if ($Palette -eq 'all') {
        @($availablePalettes.Keys)
    } else {
        @($Palette)
    }
    $captureThemes = if ($Theme -eq 'both') { @('light', 'dark') } else { @($Theme) }
    $packagesReady = Test-Path -LiteralPath '.dart_tool/package_config.json' -PathType Leaf
    foreach ($capturePalette in $capturePalettes) {
        $paletteOutput = Join-Path $OutputDirectory $capturePalette
        foreach ($captureVariant in $captureThemes) {
            $variantOutput = Join-Path $paletteOutput $captureVariant
            $manifestPath = Join-Path $variantOutput 'manifest.json'
            if ($Resume -and (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
                $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
                if (-not $manifest.captures -or @($manifest.issues | Where-Object { $_ -and $_.severity -ne 'warning' }).Count -gt 0) {
                    throw "Incomplete capture in $manifestPath. Select a new output directory to retry."
                }
                Write-Host "Skipping completed capture: $capturePalette / $captureVariant"
                continue
            }
            if (-not $packagesReady) {
                Import-Module -Name (Join-Path $PSScriptRoot 'LaunchChecks.psm1')
                Initialize-MomentumFlutterPackages -ProjectRoot $projectRoot
                $packagesReady = $true
            }
            $arguments = @(
                '--no-version-check', '--suppress-analytics', 'test', '--no-pub', 'tool/capture_screenshots_test.dart',
                "--dart-define=CAPTURE_OUTPUT=$paletteOutput",
                "--dart-define=CAPTURE_FONTS=$FontDirectory",
                "--dart-define=CAPTURE_THEME=$captureVariant",
                "--dart-define=CAPTURE_PALETTE=$capturePalette",
                "--dart-define=CAPTURE_SCREEN=$Screen",
                '--dart-define=MOMENTUM_CLOUD_SYNC_ENABLED=false'
            )
            & flutter @arguments
            if ($LASTEXITCODE -ne 0) {
                throw "Capture failed for palette $capturePalette / $captureVariant. Partial output: $OutputDirectory"
            }
            $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
            if (-not $manifest.captures -or @($manifest.issues | Where-Object { $_ -and $_.severity -ne 'warning' }).Count -gt 0) {
                throw "Incomplete capture for $capturePalette / $captureVariant. Check -Screen and $manifestPath."
            }
        }
    }
    $registryPath = Join-Path (Split-Path -Parent $OutputDirectory) '.screenshot-inventory-index.json'
    & python tool/build_screenshot_gallery.py $OutputDirectory --registry $registryPath
    if ($LASTEXITCODE -ne 0) { throw 'Gallery generation failed.' }
    Write-Host "Open this file in your browser: $OutputDirectory\index.html"
    Write-Host "Screenshot inventory: $OutputDirectory\screenshot-inventory.md"
    Write-Host 'Reference widgets, synthetic data, 390x844 layout, 780x1688 PNGs.'
    if ($Resume) { Write-Host 'Completed palette/mode runs were preserved; only missing runs were captured.' }
} finally {
    Pop-Location
}
