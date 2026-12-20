[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-f]{40}$')]
    [string]$Commit,
    [ValidateSet('patch', 'minor', 'major')]
    [string]$Bump = 'patch',
    [ValidatePattern('^[0-9a-f]{40}$')]
    [string]$SupersedeCommit,
    [switch]$StageOnly
)

$ErrorActionPreference = 'Stop'
if ($SupersedeCommit -and -not $StageOnly) {
    throw 'Use -StageOnly to supersede a production reservation.'
}
$gh = Get-Command gh -CommandType Application -ErrorAction Stop
$repository = 'rohansingh3593/Bubble-Time-Progress-App-Flutter-'
$branch = & $gh repo view $repository --json defaultBranchRef --jq '.defaultBranchRef.name'
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($branch)) {
    throw 'Could not read the default branch. Authenticate with gh auth login and check repository access.'
}

$arguments = @('workflow', 'run', 'production-release.yml', '--repo', $repository,
    '--ref', $branch, '-f', "commit=$Commit", '-f', "bump=$Bump")
if ($SupersedeCommit) { $arguments += @('-f', "supersede_commit=$SupersedeCommit") }
if ($StageOnly) { $arguments += @('-f', 'stage_only=true') }
& $gh @arguments
if ($LASTEXITCODE -ne 0) { throw 'GitHub rejected the production workflow request.' }
Write-Output 'Production workflow requested. Review the deployment in GitHub Actions.'
