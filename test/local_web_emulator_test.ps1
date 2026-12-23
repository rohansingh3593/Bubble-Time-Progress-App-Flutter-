# Exercise the watcher without a device, network access or a browser.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../script/local_web_emulator.ps1') -Serial emulator-5554

# Keep an existing development forward bound to its own emulator.
function Invoke-LocalWebAdb {
    if (($args -join ' ') -ne 'forward --list') { throw 'Unexpected ADB command.' }
    'emulator-5554 tcp:8765 tcp:8765'
}
if (-not (Test-LocalWebForward)) { throw 'Expected to find the existing forward.' }
$Serial = 'emulator-5580'
try {
    Test-LocalWebForward | Out-Null
    throw 'Accepted a forward owned by a different emulator.'
} catch {
    if ($_.Exception.Message -notlike '*belongs to emulator-5554*before using emulator-5580*') { throw }
}
$Serial = 'emulator-5554'

$first = 'a' * 32
$second = 'b' * 32
$fixture = @{
    # A missing response between polls must not cause a duplicate tab.
    polls = @($null, $first, $first, $null, $first, $second, $second)
    index = 0
    opened = @()
}
function Test-LocalWebForward {
    return $fixture.index -lt $fixture.polls.Count
}
function Get-LocalWebPage {
    param([switch]$CheckStart)
    if (-not $CheckStart) { throw 'Watch mode must use the session check.' }
    return $fixture.polls[$fixture.index]
}
function Start-Process {
    param([string]$FilePath)
    if ($FilePath -cne 'http://127.0.0.1:8765/') { throw "Unexpected address $FilePath" }
    $fixture.opened += $fixture.index
}
function Start-Sleep {
    param([int]$Seconds)
    if ($Seconds -lt 1 -or ++$fixture.index -gt 12) { throw 'Watcher did not stop on disconnect.' }
}

Watch-LocalWeb
if (($fixture.opened -join ',') -ne '1,5') { throw "Unexpected browser launches at polls $($fixture.opened)" }

# Lose the mapping between detecting a fresh session and launching the browser.
$fixture.index = 0
$fixture.opened = @()
function Test-LocalWebForward { return $fixture.index -eq 0 }
Watch-LocalWeb
if ($fixture.opened.Count -ne 0) { throw 'Watcher opened a URL after losing the ADB mapping.' }
Write-Output 'Local Web watcher tests passed.'
