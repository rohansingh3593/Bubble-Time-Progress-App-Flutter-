param(
    [switch]$Rebuild,
    [switch]$Check,
    [switch]$Backup,
    [switch]$Reset,
    [string]$Restore = '',
    [string]$Chrome = ''
)
. "$PSScriptRoot/common.ps1"

$choices = @(@($Check, $Backup, $Reset, [bool]$Restore) | Where-Object { $_ })
if ($choices.Count -gt 1) { throw 'Choose one of Check, Backup, Reset, or Restore.' }
$mode = 'run'
if ($Check) { $mode = 'check' }
elseif ($Backup) { $mode = 'backup' }
elseif ($Reset) { $mode = 'reset' }
elseif ($Restore) { $mode = 'restore' }

if (-not $Chrome) {
    $locations = @(
        (Join-Path $env:ProgramFiles 'Google/Chrome/Application/chrome.exe'),
        (Join-Path $env:LOCALAPPDATA 'Google/Chrome/Application/chrome.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Google/Chrome/Application/chrome.exe')
    )
    $Chrome = $locations | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
if (-not $Chrome) { throw 'Google Chrome is required. Supply its chrome.exe path using -Chrome.' }

$null = Get-Command node
Use-QaLock {
    Assert-Clone
    $null = Get-VerifiedBaseline
    $site = Join-Path $Root 'workspace/chrome-app'
    $proof = Join-Path $Root 'workspace/chrome-web-build.json'
    Assert-QaPath $site
    Assert-QaPath $proof
    $main = Join-Path $site 'main.dart.js'
    if ($Rebuild -or -not (Test-Path -LiteralPath $main) -or -not (Test-Path -LiteralPath $proof)) {
        Initialize-QaTools
        Invoke-Flutter (@('build','web','--no-pub','--no-web-resources-cdn','--output',$site) + $Defines) "chrome-build-$(Get-Stamp).log"
        @{commit=$Config.commit; sha256=(Get-FileHash -LiteralPath $main).Hash} |
            ConvertTo-Json | Set-Content -LiteralPath $proof -Encoding UTF8
    }
    $meta = Get-Content -LiteralPath $proof -Raw | ConvertFrom-Json
    if ($meta.commit -ne $Config.commit -or $meta.sha256 -ne (Get-FileHash -LiteralPath $main).Hash) {
        throw 'The Chrome build failed its pinned commit or checksum check. Use -Rebuild.'
    }
}
$qaChromeTemp = Join-Path $Root 'workspace/temp'
Assert-QaPath $qaChromeTemp
$previousTemp = $env:TEMP
$previousTmp = $env:TMP
try {
    $env:TEMP = $env:TMP = $qaChromeTemp
    Invoke-Checked node @((Join-Path $PSScriptRoot 'chrome_qa.mjs'),$mode,$Chrome,$Restore)
} finally {
    $env:TEMP = $previousTemp
    $env:TMP = $previousTmp
}
