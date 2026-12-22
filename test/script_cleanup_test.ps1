$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('momentum-cleanup-' + [guid]::NewGuid().ToString('N'))
$fixture = Join-Path $testRoot 'project'
$unrelated = Join-Path $testRoot 'unrelated'
$launcher = Join-Path $fixture 'script/clean_up.ps1'
$link = Join-Path $fixture 'build/output/nested/junction'

try {
    foreach ($directory in @('script', 'tool', 'build/output/nested', 'build/test-runs',
            '.dart_tool/voice_model', '.venv_backend', 'screenshots/phone', 'FreshRuns/example')) {
        New-Item -ItemType Directory -Path (Join-Path $fixture $directory) -Force | Out-Null
    }
    New-Item -ItemType Directory -Path $unrelated | Out-Null
    Copy-Item -LiteralPath (Join-Path $project 'script/clean_up.ps1') -Destination (Join-Path $fixture 'script')
    Copy-Item -LiteralPath (Join-Path $project 'tool/clean_project.py') -Destination (Join-Path $fixture 'tool')
    $generated = Join-Path $fixture 'build/output/nested/generated.txt'
    $report = Join-Path $fixture 'build/test-runs/report.txt'
    $runnerLog = Join-Path $fixture 'FreshRuns/example/script.log'
    $sample = Join-Path $fixture '.dart_tool/voice_model/sample.pcm'
    $protected = Join-Path $unrelated 'tasks.hive'
    $rootEnv = Join-Path $fixture '.env'
    $nestedEnv = Join-Path $fixture 'build/output/.env.local'
    $virtualenv = Join-Path $fixture '.venv_backend/pyvenv.cfg'
    $artifact = Join-Path $fixture 'screenshots/phone/dashboard.png'
    $tracked = Join-Path $fixture 'build/output/tracked.txt'
    $log = Join-Path $fixture 'startup.log'
    $scratch = Join-Path $fixture 'scratch notes.txt'
    $other = Join-Path $fixture 'new-source.dart'
    $nestedFile = Join-Path $fixture 'build/output/nested-checkout/nested.txt'
    New-Item -ItemType Directory (Split-Path -Parent $nestedFile) | Out-Null
    & git -C (Split-Path -Parent $nestedFile) init --quiet
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the nested Git fixture.' }
    Set-Content -LiteralPath (Join-Path $fixture 'pubspec.yaml') 'name: cleanup_fixture'
    Set-Content -LiteralPath (Join-Path $fixture '.gitignore') @(
        '/build/', '/.dart_tool/', '/.venv_backend/', '/screenshots/', '/FreshRuns/', '.env', '.env.*', '*.log'
    )
    foreach ($file in @($generated, $report, $runnerLog, $sample, $protected, $rootEnv, $nestedEnv,
            $virtualenv, $artifact, $tracked, $log, $scratch, $other, $nestedFile)) {
        Set-Content -LiteralPath $file 'synthetic fixture'
    }
    & git -C $fixture init --quiet
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the cleanup fixture.' }
    & git -C $fixture add -f -- pubspec.yaml .gitignore build/output/tracked.txt
    if ($LASTEXITCODE -ne 0) { throw 'Could not stage tracked files for the cleanup fixture.' }

    New-Item -ItemType Junction -Path $link -Target $unrelated | Out-Null
    & $launcher -Mode Full -AdditionalPath 'scratch notes.txt' -WhatIf
    if (-not (Test-Path -LiteralPath $generated) -or -not (Test-Path -LiteralPath $scratch) -or
        -not (Test-Path -LiteralPath $rootEnv)) {
        throw 'Cleanup preview changed the fixture.'
    }
    Write-Host 'PASS full cleanup preview leaves files intact'

    & $launcher
    foreach ($file in @($log, $generated)) {
        if (Test-Path -LiteralPath $file) { throw "Half cleanup left $file" }
    }
    foreach ($file in @($report, $runnerLog, $sample, $protected, $rootEnv, $nestedEnv, $virtualenv,
            $tracked, $scratch, $other, $nestedFile, $artifact, $link)) {
        if (-not (Test-Path -LiteralPath $file)) { throw "Half cleanup removed $file" }
    }
    Write-Host 'PASS half cleanup removes ignored logs and output while preserving local setup'

    try {
        & $launcher -Mode Full -AdditionalPath 'build/output/tracked.txt'
        throw 'Full cleanup accepted a tracked file as an additional path.'
    } catch {
        if ($_.Exception.Message -notlike 'Project cleanup exited with code*') { throw }
    }
    if (-not (Test-Path -LiteralPath $rootEnv)) { throw 'Invalid selection removed other files.' }

    & $launcher -Mode Full -AdditionalPath 'scratch notes.txt'
    foreach ($file in @($report, $runnerLog, $sample, $rootEnv, $nestedEnv, $virtualenv, $scratch, $artifact, $link)) {
        if (Test-Path -LiteralPath $file) { throw "Full cleanup left $file" }
    }
    foreach ($file in @($protected, $tracked, $other, $nestedFile)) {
        if (-not (Test-Path -LiteralPath $file)) { throw "Full cleanup removed $file" }
    }
    Write-Host 'PASS full cleanup removes ignored files and named extras while preserving tracked files, nested Git, and junction targets'
}
finally {
    if (Test-Path -LiteralPath $link) { [IO.Directory]::Delete($link) }
    if (Test-Path -LiteralPath $testRoot) {
        $resolved = (Resolve-Path -LiteralPath $testRoot -ErrorAction Stop).ProviderPath
        if ($resolved -cne [IO.Path]::GetFullPath($testRoot)) { throw 'Unexpected test directory.' }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
