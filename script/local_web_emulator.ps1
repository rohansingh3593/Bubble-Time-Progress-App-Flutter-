#Requires -Version 5.1
# Run after starting Local Web in Momentum on the emulator. Use -Remove to disconnect.
[CmdletBinding()]
param(
    [ValidatePattern('^emulator-[0-9]+$')]
    [string] $Serial,
    [switch] $Remove
)

$ErrorActionPreference = 'Stop'
$url = 'http://127.0.0.1:8765/'
$port = 'tcp:8765'

function Find-LocalWebAdb {
    $command = Get-Command adb -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($command) { return $command.Source }
    $roots = @($env:ANDROID_SDK_ROOT, $env:ANDROID_HOME)
    if ($env:LOCALAPPDATA) { $roots += Join-Path $env:LOCALAPPDATA 'Android/Sdk' }
    foreach ($root in $roots) {
        if (-not $root) { continue }
        $candidate = Join-Path $root 'platform-tools/adb.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    throw 'Install Android SDK Platform-Tools and set ANDROID_HOME or put adb on PATH.'
}

function Invoke-LocalWebAdb {
    & $adb @args
    if ($LASTEXITCODE -ne 0) {
        throw 'ADB failed. Check adb devices and confirm port 8765 is free on this computer.'
    }
}

function Test-LocalWebForward {
    foreach ($line in (Invoke-LocalWebAdb forward --list)) {
        $fields = $line.Trim() -split '\s+'
        if ($fields.Count -lt 3 -or $fields[1] -ne $port) { continue }
        if ($fields[0] -ne $Serial -or $fields[2] -ne $port) {
            throw 'ADB port 8765 is already forwarded elsewhere. No forwarding was changed.'
        }
        return $true
    }
    return $false
}

if ($env:ADB_SERVER_SOCKET -or $env:ANDROID_ADB_SERVER_ADDRESS) {
    throw 'Use the default local ADB server for this emulator helper.'
}
$adb = Find-LocalWebAdb
$ready = @(foreach ($line in (Invoke-LocalWebAdb devices)) {
    if ($line -cmatch '^(emulator-[0-9]+)\s+device\s*$') { $Matches[1] }
})
if (-not $Serial) {
    if ($ready.Count -ne 1) {
        throw 'Start an emulator and check adb devices. For multiple emulators specify -Serial emulator-5554.'
    }
    $Serial = $ready[0]
}
if ($Serial -cnotin $ready) { throw "Start $Serial and wait for adb devices to show it as device." }

$existing = Test-LocalWebForward
if ($Remove) {
    if ($existing) { Invoke-LocalWebAdb -s $Serial forward --remove $port }
    Write-Host "No Local Web forward remains for $Serial."
    return
}
if (-not $existing) {
    Invoke-LocalWebAdb -s $Serial forward --no-rebind $port $port | Out-Null
}

# Check the app itself before opening a browser. Never follow redirects or use a proxy.
$response = $null
try {
    $request = [System.Net.WebRequest]::Create($url)
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.Timeout = 5000
    $response = $request.GetResponse()
    if ([int]$response.StatusCode -ne 200 -or $response.Headers['X-Momentum-Local-Web'] -ne '1') {
        throw 'Unexpected response.'
    }
} catch {
    if (-not $existing -and (Test-LocalWebForward)) {
        Invoke-LocalWebAdb -s $Serial forward --remove $port
    }
    throw "Momentum Local Web did not answer on $Serial. Install the latest emulator build, start Local Web under More, keep the app visible and run this script again."
} finally {
    if ($response) { $response.Dispose() }
}

Write-Host "Opening $url for $Serial. To remove this forward, rerun with -Remove."
Start-Process -FilePath $url
