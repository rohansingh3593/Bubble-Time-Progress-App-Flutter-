# Read-only metadata inventory. Never launch an app, change users or access app-private files.
[CmdletBinding()]
param(
    [string] $Serial,
    [ValidatePattern('^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$')]
    [string] $PackageId = 'com.example.momentum',
    [switch] $ReadApkCertificate
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($PackageId -cnotmatch '\A[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+\z') {
    throw 'Supply a valid Android package ID.'
}

function Invoke-InventoryTool([string]$Tool, [string[]]$Arguments) {
    # Never send device names, serials, paths, or raw dumps to the output stream.
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    $result = @(& $Tool @Arguments 2>$null)
    if (-not $? -or $LASTEXITCODE -ne 0) {
        throw "Inventory incomplete. Check $Tool availability, authorization and profile access."
    }
    $result
}

function Get-InventorySigner([string]$UserId, [string]$Id, [string]$Code) {
    $paths = @(Invoke-InventoryTool adb ($target + @('shell','pm','path','--user',$UserId,$Id)))
    $base = @($paths | Where-Object { $_ -cmatch '^package:/data/app/[A-Za-z0-9_+=~/-]+/base\.apk$' })
    if ($base.Count -ne 1) { throw 'No unique installed base APK. Signing identity unknown.' }
    $temporary = Join-Path ([IO.Path]::GetTempPath()) ('momentum-' + [guid]::NewGuid() + '.apk')
    try {
        Invoke-InventoryTool adb ($target + @('pull',$base[0].Substring(8),$temporary)) | Out-Null
        $badging = @(Invoke-InventoryTool aapt @('dump','badging',$temporary))
        $identity = "^package: name='" + [regex]::Escape($Id) + "' versionCode='" + $Code + "'"
        if (@($badging -cmatch $identity).Count -ne 1) { throw 'APK identity changed. Retry inventory.' }
        $verified = @(Invoke-InventoryTool apksigner @('verify','--print-certs',$temporary))
        $digest = @($verified | ForEach-Object {
            if ($_ -cmatch '^Signer #\d+ certificate SHA-256 digest:\s*([A-Fa-f0-9]{64})\s*$') {
                $Matches[1].ToUpperInvariant()
            }
        })
        if ($digest.Count -ne 1) { throw 'No unique signer. Verify the signing history separately.' }
        $digest[0]
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}

$devices = @(Invoke-InventoryTool adb @('devices','-l') | Where-Object {
    $_ -cmatch '^(\S+)\s+\S+' -and $_ -notmatch '^List of devices' -and
        (!$Serial -or ($_ -split '\s+')[0] -ceq $Serial)
})
if ($devices.Count -ne 1 -or $devices[0] -cnotmatch '^\S+\s+device\s+.*\btransport_id:(\d+)\s*$') {
    throw 'Select one authorized device using -Serial and current Android platform-tools.'
}
# Pin an ADB transport instead of silently following a replacement device.
$target = @('-t',$Matches[1])
$profiles = @(Invoke-InventoryTool adb ($target + @('shell','pm','list','users')) | ForEach-Object {
    if ($_ -cmatch '^\s*UserInfo\{(\d+):') { $Matches[1] }
    elseif ($_ -notmatch '^\s*(Users:)?\s*$') { throw 'Unexpected profile list. Inventory incomplete.' }
})
if (!$profiles.Count) { throw 'Could not identify Android profiles.' }

$pattern = '^' + [regex]::Escape($PackageId) + '(?:\.(?:recovery|upgrade))?(?:\.(?:dev|profile))?$'
$inventory = @(foreach ($userId in $profiles) {
    $packages = @(Invoke-InventoryTool adb ($target + @('shell','pm','list','packages','-i','--user',$userId,$PackageId)))
    foreach ($line in $packages) {
        if ($line -cnotmatch '^package:(\S+)(?:\s+installer=(\S+))?\s*$') {
            throw 'Incomplete package list. Check all profile permissions.'
        }
        $id = $Matches[1]
        $source = $Matches[2]
        if ($id -cnotmatch $pattern) { continue }
        $info = @(Invoke-InventoryTool adb ($target + @('shell','dumpsys','package',$id)))
        $codes = @($info | ForEach-Object { if ($_ -cmatch '^\s*versionCode=(\d+)\b') { $Matches[1] } })
        $names = @($info | ForEach-Object { if ($_ -cmatch '^\s*versionName=([a-zA-Z0-9.+_-]+)\s*$') { $Matches[1] } })
        if ($codes.Count -ne 1 -or $names.Count -ne 1) { throw 'Missing or ambiguous installed version.' }
        $signer = 'NOT CHECKED'
        if ($ReadApkCertificate) { $signer = Get-InventorySigner $userId $id $codes[0] }
        [pscustomobject]@{
            ProfileId = $userId
            Package = $id
            Variant = if ($id -ceq $PackageId) { 'Base' } else { 'Isolated' }
            VersionName = $names[0]
            VersionCode = $codes[0]
            Installer = if ($source -and $source -ne 'null') { $source } else { 'UNKNOWN' }
            SignerSHA256 = $signer
        }
    }
})
if (!$inventory.Count) { throw 'No matching installation in visible profiles. Check the exact base ID.' }
$inventory
