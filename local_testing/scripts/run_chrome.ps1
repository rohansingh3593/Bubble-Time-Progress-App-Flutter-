param(
    [switch]$Rebuild,
    [switch]$Watch,
    [switch]$Check,
    [switch]$Backup,
    [switch]$Reset,
    [string]$Restore = '',
    [string]$Chrome = '',
    [ValidateSet('chrome-app','chrome-watch-a','chrome-watch-b')][string]$BuildOnly,
    [switch]$RefreshDependencies
)
. "$PSScriptRoot/common.ps1"

$choices = @(@($Watch, $Check, $Backup, $Reset, [bool]$Restore, [bool]$BuildOnly) | Where-Object { $_ })
if ($choices.Count -gt 1) { throw 'Choose one Chrome QA mode at a time.' }
$mode = 'run'
if ($Watch) { $mode = 'watch' }
elseif ($Check) { $mode = 'check' }
elseif ($Backup) { $mode = 'backup' }
elseif ($Reset) { $mode = 'reset' }
elseif ($Restore) { $mode = 'restore' }

if (-not $BuildOnly -and -not $Chrome) {
    $locations = @(
        (Join-Path $env:ProgramFiles 'Google/Chrome/Application/chrome.exe'),
        (Join-Path $env:LOCALAPPDATA 'Google/Chrome/Application/chrome.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Google/Chrome/Application/chrome.exe')
    )
    $Chrome = $locations | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
if (-not $BuildOnly -and -not $Chrome) { throw 'Google Chrome is required. Supply its chrome.exe path using -Chrome.' }

Use-QaLock {
    Assert-AppCheckout
    $hasBaseline = Test-Path -LiteralPath (Get-BaselineFolder)
    if ($hasBaseline) {
        $null = Get-VerifiedBaseline
    } else {
        Initialize-QaTools
        $null = Initialize-QaBaseline
    }
    if ($Watch) {
        if ($hasBaseline) { Initialize-QaTools }
        return
    }
    $output = if ($BuildOnly) { $BuildOnly } else { 'chrome-app' }
    $site = Join-Path $WorkspaceRoot $output
    $proofName = if ($output -eq 'chrome-app') { 'chrome-web-build.json' } else { "$output.json" }
    $proof = Join-Path $WorkspaceRoot $proofName
    Assert-QaPath $site
    Assert-QaPath $proof
    $main = Join-Path $site 'main.dart.js'
    $sourceId = Get-AppSourceId
    if ($Rebuild -or -not (Test-QaBuild $main $proof $sourceId)) {
        if ($hasBaseline) { Initialize-QaTools }
        Initialize-QaFlutterPackages -RefreshDependencies:$RefreshDependencies
        Invoke-Flutter (@('build','web','--no-pub','--no-web-resources-cdn','--output',$site) + $Defines) "chrome-build-$(Get-Stamp).log"
        Save-QaBuildProof $main $proof $sourceId
    }
}
if ($BuildOnly) { return }
$null = Get-Command node
$launcherArgs = @((Join-Path $PSScriptRoot 'chrome_qa.mjs'),$mode,$Chrome)
if ($Watch) {
    $shell = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
    $launcherArgs += Join-Path $PSHOME $shell
    if ($Rebuild) { $launcherArgs += 'rebuild' }
} elseif ($Restore) { $launcherArgs += $Restore }
$qaChromeTemp = Join-Path $WorkspaceRoot 'temp'
Assert-QaPath $qaChromeTemp
New-Item -ItemType Directory -Path $qaChromeTemp -Force | Out-Null
$previousTemp = $env:TEMP
$previousTmp = $env:TMP
try {
    $env:TEMP = $env:TMP = $qaChromeTemp
    Invoke-Checked node $launcherArgs
} finally {
    $env:TEMP = $previousTemp
    $env:TMP = $previousTmp
}
