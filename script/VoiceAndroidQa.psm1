Set-StrictMode -Version Latest

$developmentPackage = 'com.example.momentum.dev'
$releasePackage = 'com.example.momentum'

function Get-VoiceEmulatorIdentity($Adb, $Serial) {
    if ($Serial -cnotmatch '^emulator-[0-9]+$') {
        throw 'An explicit emulator serial is required for Android QA.'
    }
    $row = @(& $Adb devices -l | Where-Object {
        $_ -cmatch ('^' + [regex]::Escape($Serial) + '\s+device\s+.*\btransport_id:[0-9]+\b')
    })
    if ($LASTEXITCODE -ne 0 -or $row.Count -ne 1) {
        throw 'The selected emulator transport could not be verified.'
    }
    $qemu = (& $Adb -s $Serial shell getprop ro.boot.qemu | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $qemu -cne '1') {
        throw 'The selected device did not identify as an emulator.'
    }
    $name = @(& $Adb -s $Serial emu avd name |
        ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($LASTEXITCODE -ne 0 -or $name.Count -ne 2 -or
        $name[0] -cnotmatch '^[A-Za-z0-9_.-]+$' -or $name[1] -cne 'OK') {
        throw 'The selected AVD identity could not be verified.'
    }
    [pscustomobject]@{ Serial = $Serial; Transport = $row[0].Trim(); Name = $name[0].Trim() }
}

function Assert-VoiceEmulator($Adb, $Device) {
    $current = Get-VoiceEmulatorIdentity $Adb $Device.Serial
    if ($current.Transport -cne $Device.Transport -or $current.Name -cne $Device.Name) {
        throw 'The selected emulator changed during verification.'
    }
}

function Get-VoiceApkPackage($Aapt, $Apk) {
    if (-not (Test-Path -LiteralPath $Apk -PathType Leaf)) { throw 'The expected APK is missing.' }
    $lines = @(& $Aapt dump badging $Apk | Where-Object { $_ -cmatch "^package: name='[^']+'" })
    if ($LASTEXITCODE -ne 0 -or $lines.Count -ne 1 -or $lines[0] -cnotmatch "^package: name='([^']+)'") {
        throw 'The APK application ID could not be verified.'
    }
    $Matches[1]
}

function Save-VoicePackageInventory($Adb, $Device, $Path) {
    Assert-VoiceEmulator $Adb $Device
    $packages = @(& $Adb -s $Device.Serial shell pm list packages -f)
    if ($LASTEXITCODE -ne 0 -or $packages.Count -eq 0 -or
        @($packages | Where-Object { $_ -notmatch '^package:.+=\S+$' }).Count -gt 0) {
        throw 'Android package inventory could not be verified.'
    }
    $release = @($packages | Where-Object { $_ -cmatch ('=' + [regex]::Escape($releasePackage) + '$') })
    if ($release.Count -gt 1) { throw 'The release package inventory is ambiguous.' }
    if ($release.Count -eq 1) {
        $package = @(& $Adb -s $Device.Serial shell dumpsys package $releasePackage)
        if ($LASTEXITCODE -ne 0) { throw 'The release package metadata could not be read.' }
        $details = @($package | Where-Object {
            $_ -match '^\s*((versionCode|versionName|firstInstallTime|lastUpdateTime|dataDir)=)'
        } | ForEach-Object { $_.Trim() } | Sort-Object)
        if (-not @($details | Where-Object { $_ -match '^versionCode=' }) -or
            -not @($details | Where-Object { $_ -match '^lastUpdateTime=' })) {
            throw 'The release package metadata could not be verified.'
        }
        $release += $details
    }
    (@("ADB serial $($Device.Serial)", "AVD $($Device.Name)") + $packages + @('Release metadata') + $release) |
        Set-Content -LiteralPath $Path -Encoding UTF8
    [pscustomobject]@{
        Release = $release -join "`n"
        HasDevelopment = @($packages | Where-Object {
            $_ -cmatch ('=' + [regex]::Escape($developmentPackage) + '$')
        }).Count -eq 1
    }
}

function Invoke-VerifiedVoiceAndroidOperation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Adb,
        [Parameter(Mandatory)] $Aapt,
        [Parameter(Mandatory)] $Device,
        [Parameter(Mandatory)] [string] $Apk,
        [Parameter(Mandatory)] [string] $InventoryPrefix,
        [Parameter(Mandatory)] [scriptblock] $InvokeLogged,
        [string] $Flutter,
        [string] $Target,
        [string] $Driver
    )
    if ((Get-VoiceApkPackage $Aapt $Apk) -cne $developmentPackage) {
        throw "Android QA requires an APK with application ID $developmentPackage."
    }
    $Apk = (Resolve-Path -LiteralPath $Apk -ErrorAction Stop).ProviderPath
    $apkHash = (Get-FileHash -LiteralPath $Apk -Algorithm SHA256 -ErrorAction Stop).Hash
    $before = Save-VoicePackageInventory $Adb $Device "$InventoryPrefix-before.txt"
    Write-Host "Android QA preflight verified $developmentPackage on $($Device.Serial) ($($Device.Name))."
    $result = $null
    try {
        Assert-VoiceEmulator $Adb $Device
        if ((Get-VoiceApkPackage $Aapt $Apk) -cne $developmentPackage -or
            (Get-FileHash -LiteralPath $Apk -Algorithm SHA256 -ErrorAction Stop).Hash -cne $apkHash) {
            throw 'The verified development APK changed before launch.'
        }
        if ($Target) {
            if (-not $Flutter -or -not (Test-Path -LiteralPath $Driver -PathType Leaf)) {
                throw 'The Flutter integration driver is unavailable.'
            }
            # The installed SDK resolves drive's application package from this
            # exact binary. Test teardown previously used the base Gradle ID.
            $result = & $InvokeLogged $Flutter @('drive', '--no-pub', '--debug',
                '--flavor', 'safe', '-d', $Device.Serial, '--target', $Target,
                '--driver', $Driver, '--use-application-binary', $Apk, '--keep-app-running')
        } else {
            $result = & $InvokeLogged $Adb @('-s', $Device.Serial, 'install', '-r', $Apk)
        }
    } finally {
        $after = Save-VoicePackageInventory $Adb $Device "$InventoryPrefix-after.txt"
        if ($before.Release -cne $after.Release) {
            throw 'The protected release package changed. Review the package inventories.'
        }
        Write-Host "Android QA post-check verified the release package state on $($Device.Serial)."
    }
    if ($null -eq $result -or ($result.Exit -eq 0 -and -not $after.HasDevelopment)) {
        throw 'The verified development package could not be confirmed after the run.'
    }
    $result
}

Export-ModuleMember -Function Get-VoiceEmulatorIdentity, Get-VoiceApkPackage, Invoke-VerifiedVoiceAndroidOperation
