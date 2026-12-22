<#
.SYNOPSIS
Runs Momentum with cloud sync pointed at a development API and WebSocket server.

.DESCRIPTION
Run the examples from the repository root. Start the backend first using server_run.ps1.
The script resolves the app project, detects a LAN IPv4 address when no API host is
supplied, and passes the API and WebSocket settings to Flutter. In the running app,
open Settings and enter the token under Connect cloud sync.
The debug session stays in the current terminal.

.PARAMETER DeviceId
Flutter device ID from flutter devices. Omit it to let Flutter select the target.

.PARAMETER ApiHost
Backend hostname or IPv4 address without a scheme or port. Defaults to a detected
LAN IPv4 address. Use 10.0.2.2 for a standard Android emulator reaching the host.

.PARAMETER Port
Backend HTTP and WebSocket port. Defaults to 8000.

.PARAMETER SkipPubGet
Uses existing dependencies without running pub get.

.PARAMETER Flavor
Product flavor to pass to Flutter. Set it to safe when targeting this project's Android app.
Omit it for a target without product flavors.

.EXAMPLE
.\script\mobile_api_run.ps1

.EXAMPLE
.\script\mobile_api_run.ps1 -DeviceId emulator-5554 -ApiHost 10.0.2.2 -Flavor safe
Use flutter devices to list the actual device IDs.

.EXAMPLE
.\script\mobile_api_run.ps1 -DeviceId 'YOUR_ANDROID_DEVICE_ID' -ApiHost 192.168.1.8 -Port 8001 -Flavor safe -SkipPubGet
Replace the device ID and LAN address with those of your development setup.

.NOTES
Requires Flutter and network access from the chosen device to the backend.
mobile_lan_check.ps1 can help locate a host URL when testing on a phone.
#>

[CmdletBinding()]
param(
    [string]$DeviceId = "",
    [string]$ApiHost = "",
    [ValidateRange(1, 65535)][int]$Port = 8000,
    [switch]$SkipPubGet,
    [string]$Flavor = ""
)

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
Import-Module -Name (Join-Path $PSScriptRoot 'LaunchChecks.psm1')

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)] [string]$FilePath,
        [string[]]$Arguments = @()
    )

    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "'$FilePath $($Arguments -join ' ')' exited with code $LASTEXITCODE."
    }
}

function Get-LanAddress {
    $address = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.IPAddress -notlike "127.*" -and
            $_.IPAddress -notlike "169.254.*" -and
            $_.IPAddress -notlike "192.168.56.*" -and
            $_.InterfaceAlias -notlike "*VirtualBox*" -and
            $_.InterfaceAlias -notlike "*VMware*" -and
            $_.InterfaceAlias -notlike "*Hyper-V*"
        } |
        Select-Object -ExpandProperty IPAddress -First 1

    if ($address) {
        return $address
    }

    return ipconfig |
        Select-String "IPv4 Address" |
        ForEach-Object {
            if ($_.Line -match ":\s*([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)") {
                $matches[1]
            }
        } |
        Where-Object {
            $_ -notlike "127.*" -and
            $_ -notlike "169.254.*" -and
            $_ -notlike "192.168.56.*"
        } |
        Select-Object -First 1
}

$resolvedHost = if ([string]::IsNullOrWhiteSpace($ApiHost)) { Get-LanAddress } else { $ApiHost }
if ([string]::IsNullOrWhiteSpace($resolvedHost)) {
    throw "Could not find a LAN IPv4 address. Pass -ApiHost manually, for example -ApiHost 192.168.1.8."
}

if ([Uri]::CheckHostName($resolvedHost) -eq [UriHostNameType]::Unknown) {
    throw '-ApiHost must be a hostname or IP address without a scheme or port.'
}
$apiBaseUrl = [UriBuilder]::new('http', $resolvedHost, $Port).Uri.GetLeftPart([UriPartial]::Authority)
$wsUrl = [UriBuilder]::new('ws', $resolvedHost, $Port, '/ws').Uri.AbsoluteUri

Push-Location $root
try {
    Initialize-MomentumFlutterPackages -ProjectRoot $root -SkipPubGet:$SkipPubGet

    Write-Host ""
    Write-Host "Running Momentum with cloud sync:"
    Write-Host "  API: $apiBaseUrl"
    Write-Host "  WebSocket: $wsUrl"
    Write-Host "  Open Settings > Connect cloud sync to enter your token."
    Write-Host ""

    $arguments = @(
        "run", "--no-pub",
        "--dart-define=MOMENTUM_CLOUD_SYNC_ENABLED=true",
        "--dart-define=MOMENTUM_API_BASE_URL=$apiBaseUrl",
        "--dart-define=MOMENTUM_WS_URL=$wsUrl"
    )

    if (-not [string]::IsNullOrWhiteSpace($DeviceId)) {
        $arguments += @("-d", $DeviceId)
    }
    if (-not [string]::IsNullOrWhiteSpace($Flavor)) {
        $arguments += @("--flavor", $Flavor)
    }

    # This project's Android flavors and Windows build bundle the voice model.
    if (-not [string]::IsNullOrWhiteSpace($Flavor) -or $DeviceId -ieq 'windows') {
        Initialize-MomentumVoiceModel -ProjectRoot $root
    }
    Invoke-Native -FilePath flutter -Arguments $arguments
}
finally {
    Pop-Location
}
