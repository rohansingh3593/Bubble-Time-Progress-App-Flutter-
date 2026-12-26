#Requires -Version 5.1
# -Watch waits for each Start Local Web tap. With no switch, open the page once.
[CmdletBinding(DefaultParameterSetName = 'Once')]
param(
    [ValidatePattern('^emulator-[0-9]+$')]
    [string] $Serial,
    [Parameter(ParameterSetName = 'Remove')]
    [switch] $Remove,
    [Parameter(ParameterSetName = 'Watch')]
    [switch] $Watch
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
            throw "ADB port 8765 already belongs to $($fields[0]) and forwards to $($fields[2]). Free that port before using $Serial."
        }
        return $true
    }
    return $false
}

# The app serves only one fixed address. Never follow a redirect or launch
# an address from a device response. HEAD contains no pairing or task data.
function Get-LocalWebPage {
    param([switch] $CheckStart)

    $response = $null
    try {
        $request = [System.Net.WebRequest]::Create($url)
        $request.Proxy = $null
        $request.AllowAutoRedirect = $false
        $request.KeepAlive = $false
        $request.Timeout = 3000
        if ($CheckStart) { $request.Method = 'HEAD' }
        $response = $request.GetResponse()
        if ([int]$response.StatusCode -ne 200 -or
            $response.Headers['X-Momentum-Local-Web'] -cne '1') { return }
        if (-not $CheckStart) { return $true }
        $id = $response.Headers['X-Momentum-Open']
        if ($id -cmatch '^[0-9a-f]{32}$') { return $id }
    } catch [System.Net.WebException] {
        # Normal while Local Web is stopped or the emulator is still booting.
        if ($_.Exception.Response) { $_.Exception.Response.Dispose() }
    } finally {
        if ($response) { $response.Dispose() }
    }
}

function Watch-LocalWeb {
    Write-Host "Waiting for Start Local Web on $Serial. Press Ctrl+C to stop watching."
    $opened = [System.Collections.Generic.HashSet[string]]::new()
    $untilCheck = 0
    while ($true) {
        # ADB drops its mapping when the emulator exits. Also respect -Remove.
        if ($untilCheck -le 0) {
            if (-not (Test-LocalWebForward)) { return }
            $untilCheck = 5
        }
        $id = Get-LocalWebPage -CheckStart
        if ($id -and -not $opened.Contains($id)) {
            if (-not (Test-LocalWebForward)) { return }
            Start-Process -FilePath $url
            [void]$opened.Add($id)
            Write-Host "Opened $url for this session."
        }
        $untilCheck--
        Start-Sleep -Seconds 1
    }
}

# Dot-sourcing exposes the functions for tests without connecting to ADB.
if ($MyInvocation.InvocationName -eq '.') { return }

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
if ($Serial -cnotin $ready) {
    $available = if ($ready.Count) { $ready -join ', ' } else { 'none' }
    throw "Start $Serial and wait for adb devices to show it as device. ADB reports these ready emulators: $available."
}

$existing = Test-LocalWebForward
if ($Remove) {
    if ($existing) { Invoke-LocalWebAdb -s $Serial forward --remove $port }
    Write-Host "No Local Web forward remains for $Serial."
    return
}

$mutex = $null
$created = $false
$keepForward = $false
try {
    if ($Watch) {
        # Multiple launcher runs must not open duplicate tabs.
        $first = $false
        $mutex = [System.Threading.Mutex]::new($false, 'Local\Momentum.LocalWeb.8765', [ref]$first)
        if (-not $first) {
            Write-Host 'A Momentum Local Web watcher is already running.'
            return
        }
    }
    if (-not $existing) {
        Invoke-LocalWebAdb -s $Serial forward --no-rebind $port $port | Out-Null
        $created = $true
    }
    if ($Watch) {
        $Host.UI.RawUI.WindowTitle = "Momentum Local Web - $Serial"
        Watch-LocalWeb
    } else {
        if (-not (Get-LocalWebPage)) {
            throw "Momentum Local Web did not answer on $Serial. Start Local Web under More and keep the app visible."
        }
        Write-Host "Opening $url for $Serial. To remove this forward, rerun with -Remove."
        Start-Process -FilePath $url
        $keepForward = $true
    }
} finally {
    try {
        if ($created -and -not $keepForward -and (Test-LocalWebForward)) {
            Invoke-LocalWebAdb -s $Serial forward --remove $port
        }
    } finally {
        if ($mutex) { $mutex.Dispose() }
    }
}
