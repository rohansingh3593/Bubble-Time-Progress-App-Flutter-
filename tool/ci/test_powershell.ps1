$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force ci-results | Out-Null
& {
    $issues = @()
    $scripts = & git ls-files -- '*.ps1' '*.psm1'
    if ($LASTEXITCODE -ne 0) { throw 'Could not list tracked PowerShell files.' }
    foreach ($script in $scripts) {
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile(
            (Resolve-Path -LiteralPath $script).Path, [ref]$tokens, [ref]$errors) | Out-Null
        $issues += $errors | ForEach-Object { "${script}:$($_.Extent.StartLineNumber) $($_.Message)" }
    }
    $tests = @('android_qa_guard_test.ps1', 'script_cleanup_test.ps1', 'launch_reliability_test.ps1', 'inspect_momentum_test.ps1')
    foreach ($test in $tests) {
        try {
            & (Join-Path 'test' $test)
            "PASS $test"
        } catch {
            $issues += "${test}: $($_.Exception.Message)"
        }
    }
    if ($issues.Count) {
        $issues
        throw 'PowerShell validation failed.'
    }
} | Tee-Object -FilePath ci-results/powershell.log
