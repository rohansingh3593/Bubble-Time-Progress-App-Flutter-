param([switch]$CaptureBaseline)
. "$PSScriptRoot/common.ps1"
Assert-AppCheckout

$env:GIT_OPTIONAL_LOCKS = '0'
$repo = $AppRoot
$beforePath = Join-Path $ReportsRoot 'original-before.json'
Assert-QaPath $beforePath
$savedBaseline = $beforePath
if (-not (Test-Path -LiteralPath $savedBaseline -PathType Leaf)) {
    $savedBaseline = Join-Path $Root 'reports/original-before.json'
    Assert-QaPath $savedBaseline
}
if (-not $CaptureBaseline -and -not (Test-Path -LiteralPath $savedBaseline -PathType Leaf)) {
    throw 'The Git baseline is missing. Run setup.ps1 or verify_isolation.ps1 -CaptureBaseline.'
}
$after = [ordered]@{
    head = (Invoke-Checked git @('-C',$repo,'rev-parse','HEAD'))
    branch = (Invoke-Checked git @('-C',$repo,'branch','--show-current'))
    refs = @(Invoke-Checked git @('-C',$repo,'for-each-ref','--format=%(refname) %(objectname)'))
    status = @(Invoke-Checked git @('-C',$repo,'status','--porcelain=v1','--untracked-files=all'))
    trackedDiffHash = (& git -C $repo diff HEAD --binary | git -C $repo hash-object --stdin)
}
New-Item -ItemType Directory -Path $ReportsRoot -Force | Out-Null
if ($CaptureBaseline) {
    if (Test-Path -LiteralPath $savedBaseline -PathType Leaf) {
        $archive = Join-Path $ReportsRoot "original-before-$(Get-Stamp).json"
        Assert-QaPath $archive
        Copy-Item -LiteralPath $savedBaseline -Destination $archive
    }
    $after | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $beforePath -Encoding UTF8
    Write-Host 'Recorded the original checkout state for future isolation checks.'
    return
}
$before = Get-Content -LiteralPath $savedBaseline -Raw | ConvertFrom-Json
$after | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $ReportsRoot 'original-after.json') -Encoding UTF8
$codexSnapshotPrefix = 'refs/codex/turn-diffs/'
$beforeRefs = @($before.refs | Where-Object { -not $_.StartsWith($codexSnapshotPrefix, 'Ordinal') })
$afterRefs = @($after.refs | Where-Object { -not $_.StartsWith($codexSnapshotPrefix, 'Ordinal') })
$originalMatches = ($before.head -eq $after.head -and $before.branch -eq $after.branch -and
    $before.trackedDiffHash -eq $after.trackedDiffHash -and
    ($beforeRefs -join [char]10) -ceq ($afterRefs -join [char]10) -and
    ($before.status -join [char]10) -ceq ($after.status -join [char]10))
@{originalGitStateMatches=$originalMatches; appCheckout=$AppRoot; head=$after.head;
    originalBranch=$after.branch; originalTrackedDiffHash=$after.trackedDiffHash;
    productionStorageInspected=$false; scope='Branches, Git refs, status and tracked diff fingerprint';
    ignoredSnapshotRefPrefix=$codexSnapshotPrefix} |
    ConvertTo-Json | Set-Content -LiteralPath (Join-Path $ReportsRoot 'isolation-verification.json') -Encoding UTF8
if (-not $originalMatches) { throw 'Original repository snapshot differs. Review the before and after reports.' }
Write-Host 'The main checkout and Git refs match the captured state.'
