<#
.SYNOPSIS
Removes generated Flutter files and matching Windows application data.

.DESCRIPTION
Run the examples from the repository root. This destructive script stops matching
Windows app processes, calls flutter clean when Flutter is on PATH, and removes
generated project directories. It also recursively deletes selected application
data directories under LOCALAPPDATA and APPDATA.

The default app-data cleanup includes the com.example directory and top-level
folders whose names contain bubble, progress, task, streak, journal, or journey.
Unrelated applications and user data can match those names. Inspect and back up
the matching locations before running the default cleanup.

.PARAMETER DeepScan
Also recursively searches both app-data roots and deletes files ending in .hive,
.lock, .db, .sqlite, .sqlite3, or .isar. This can delete storage from unrelated
applications across the current Windows user's profile.

.EXAMPLE
.\script\clean_up.ps1
Runs the default build and application-data cleanup. Back up matching data first.

.EXAMPLE
.\script\clean_up.ps1 -DeepScan
Adds broad database and lock-file deletion. Use this only in a disposable test profile.

.NOTES
This script is intended for Windows and targets the current user's app-data roots as
well as the project. Get-Help .\script\clean_up.ps1 -Full displays help safely.
#>

[CmdletBinding()]
param(
  [switch]$DeepScan
)

$ErrorActionPreference = 'Continue'
$projectRoot = (Resolve-Path -LiteralPath (Split-Path -Parent $PSScriptRoot)).ProviderPath
$projectPrefix = $projectRoot + [System.IO.Path]::DirectorySeparatorChar

Write-Host '--- Flutter Windows local data cleanup ---' -ForegroundColor Cyan

# Known app identifiers from windows runner files.
$appExeName = 'momentum'
$appProductNames = @('momentum', 'Bubble-Time-Progress-App-Flutter-')

# Stop likely running app processes (safe if not running)
$processNames = @($appExeName, 'Runner') + $appProductNames
foreach ($name in $processNames | Select-Object -Unique) {
  Get-Process -Name $name -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

# Flutter-generated project cleanup
if (Get-Command flutter -ErrorAction SilentlyContinue) {
  Push-Location -LiteralPath $projectRoot
  try {
    flutter clean
  } finally {
    Pop-Location
  }
} else {
  Write-Host 'flutter command not found; skipping flutter clean.' -ForegroundColor Yellow
}

# Remove project-local generated folders if they still exist
$projectPaths = @(
  '.dart_tool',
  'build',
  'windows/flutter/ephemeral'
)
foreach ($path in $projectPaths) {
  $target = Join-Path $projectRoot $path
  if (Test-Path -LiteralPath $target) {
    $resolvedTarget = (Resolve-Path -LiteralPath $target).ProviderPath
    if (-not $resolvedTarget.StartsWith($projectPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
      throw "Refusing to remove path outside repository: $resolvedTarget"
    }
    Remove-Item -LiteralPath $resolvedTarget -Recurse -Force
    Write-Host "Deleted: $path"
  } else {
    Write-Host "Not found: $path"
  }
}

# Deterministic app-data cleanup locations for Flutter Windows apps.
$exactTargets = New-Object System.Collections.Generic.HashSet[string]
$baseDirs = @("$env:LOCALAPPDATA", "$env:APPDATA")

foreach ($base in $baseDirs) {
  if (-not (Test-Path $base)) { continue }

  foreach ($name in $appProductNames + @($appExeName, 'com.example')) {
    [void]$exactTargets.Add((Join-Path $base $name))
  }

  # Typical Flutter path_provider app support locations.
  [void]$exactTargets.Add((Join-Path $base (Join-Path 'com.example' $appExeName)))
}

# Fast keyword folder scan (top-level only, avoids hangs)
$keywords = @('bubble', 'progress', 'task', 'streak', 'journal', 'journey')
foreach ($root in $baseDirs) {
  if (-not (Test-Path $root)) { continue }
  Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $n = $_.Name.ToLowerInvariant()
    if ($keywords | Where-Object { $n -like "*$_*" }) {
      [void]$exactTargets.Add($_.FullName)
    }
  }
}

# Delete known directories first.
foreach ($target in $exactTargets) {
  if (Test-Path $target) {
    Remove-Item -Path $target -Recurse -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path $target)) {
      Write-Host "Deleted app data: $target"
    } else {
      Write-Host "Could not fully delete (in use/permission): $target" -ForegroundColor Yellow
    }
  }
}

# Optional deep scan for remaining DB/storage files under appdata.
if ($DeepScan) {
  Write-Host 'DeepScan enabled: searching recursively for storage files. This can take time...' -ForegroundColor Yellow
  foreach ($root in $baseDirs) {
    if (-not (Test-Path $root)) { continue }
    Get-ChildItem -Path $root -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
      $_.Extension -in '.hive', '.lock', '.db', '.sqlite', '.sqlite3', '.isar'
    } | ForEach-Object {
      $file = $_.FullName
      Remove-Item -Path $file -Force -ErrorAction SilentlyContinue
      if (-not (Test-Path $file)) {
        Write-Host "Deleted storage file: $file"
      }
    }
  }
}

Write-Host 'Cleanup complete.' -ForegroundColor Cyan
