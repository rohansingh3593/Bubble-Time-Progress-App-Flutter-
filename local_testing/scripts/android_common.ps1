[CmdletBinding(PositionalBinding = $false)]
param(
    [Alias('Rebuild')][switch]$LaunchRebuild,
    [Alias('Headless')][switch]$LaunchHeadless,
    [Alias('CaptureOnly')][switch]$LaunchCaptureOnly,
    [Alias('LocalWeb')][switch]$LaunchLocalWeb
)

# The QA scripts dot-source this file to load its functions.
if ($MyInvocation.InvocationName -ne '.') {
    $launcher = Join-Path $PSScriptRoot 'run_android.ps1'
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
        throw 'The Android QA launcher is missing. Restore local_testing/scripts/run_android.ps1 and retry.'
    }
    & $launcher -Rebuild:$LaunchRebuild -Headless:$LaunchHeadless -CaptureOnly:$LaunchCaptureOnly -LocalWeb:$LaunchLocalWeb
    return
}

function Initialize-AndroidTools {
    Initialize-QaTools
    $android = $Config.android
    if ($android.package -ne 'com.example.momentum.dev' -or $android.flavor -ne 'safe' -or
        $android.activity -ne 'com.example.momentum.MainActivity' -or
        $android.avd_name -notmatch '^Momentum_Local_QA_[0-9a-f]{7}$' -or
        $android.port -lt 5556 -or $android.port -gt 5680 -or $android.port % 2 -ne 0) {
        throw 'Android settings do not match the QA package and emulator requirements.'
    }
    $sdk = $android.sdk
    if (-not $sdk) { $sdk = $env:ANDROID_HOME }
    if (-not $sdk) { $sdk = $env:ANDROID_SDK_ROOT }
    if (-not $sdk) { $sdk = Join-Path $env:LOCALAPPDATA 'Android/sdk' }
    $script:Sdk = [IO.Path]::GetFullPath($sdk)
    $env:ANDROID_HOME = $env:ANDROID_SDK_ROOT = $Sdk
    $script:Adb = Join-Path $Sdk 'platform-tools/adb.exe'
    $script:Emulator = Join-Path $Sdk 'emulator/emulator.exe'
    $script:AvdManager = Join-Path $Sdk 'cmdline-tools/latest/bin/avdmanager.bat'
    $script:Package = $android.package
    $script:Serial = "emulator-$($android.port)"
    $script:AvdFolder = Join-Path $env:ANDROID_AVD_HOME "$($android.avd_name).avd"
    $script:AvdIni = Join-Path $env:ANDROID_AVD_HOME "$($android.avd_name).ini"
    $script:AvdMarker = Join-Path $AndroidState 'dedicated-avd.json'
    $script:AppMarker = Join-Path $AndroidState 'android-app-owner.json'
    foreach ($path in @($AvdFolder, $AvdIni, $AvdMarker, $AppMarker)) { Assert-QaPath $path }
    if (-not (Test-Path -LiteralPath $Adb -PathType Leaf)) { throw "Missing Android tool: $Adb" }
}

function Invoke-Adb([string[]]$Arguments) {
    Invoke-Checked $Adb (@('-s', $Serial) + $Arguments)
}

function Assert-DedicatedAvd {
    if (-not (Test-Path -LiteralPath $AvdMarker -PathType Leaf)) {
        throw 'The dedicated Android QA emulator registration is missing. Run local_testing/scripts/run_android.ps1 to initialize fresh QA state.'
    }
    if (-not (Test-Path -LiteralPath $AvdIni -PathType Leaf) -or
        -not (Test-Path -LiteralPath $AvdFolder -PathType Container)) {
        throw 'The registered Android QA emulator storage is incomplete. Close the QA emulator and move its remaining AVD files and ownership markers to a backup folder before recreating it.'
    }
    $owner = Get-Content -LiteralPath $AvdMarker -Raw | ConvertFrom-Json
    $paths = @(Get-Content -LiteralPath $AvdIni | Where-Object { $_ -match '^path=' })
    if ($paths.Count -ne 1 -or [IO.Path]::GetFullPath($paths[0].Substring(5)) -ne $AvdFolder -or
        $owner.avd -ne $Config.android.avd_name -or $owner.image -ne $Config.android.image -or
        $owner.port -ne $Config.android.port -or $owner.commit -ne $Config.fixture_id) {
        throw 'The registered AVD identity or storage path differs from QA configuration.'
    }
}

function Assert-AndroidDevice {
    Assert-DedicatedAvd
    if (-not ((Invoke-Checked $Adb @('devices')) | Where-Object { $_ -match ('^' + $Serial + '\s+device\s*$') })) {
        throw "The dedicated emulator is not ready: $Serial"
    }
    $identity = @(Invoke-Adb @('emu','avd','name') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($identity.Count -lt 2 -or $identity[0] -ne $Config.android.avd_name -or $identity[-1] -ne 'OK' -or
        (Invoke-Adb @('shell','getprop','ro.kernel.qemu')) -ne '1') {
        throw 'ADB did not confirm the expected virtual device.'
    }
}

function Assert-AndroidOffline {
    $airplane = Invoke-Adb @('shell','settings','get','global','airplane_mode_on')
    $network = Invoke-Adb @('shell','dumpsys','connectivity')
    if ($airplane -ne '1' -or -not ($network | Where-Object { $_.Trim() -eq 'Active default network: none' })) {
        throw 'The dedicated emulator has active connectivity.'
    }
}

function Start-QaAvd([switch]$ShowEmulator) {
    $attached = @(Invoke-Checked $Adb @('devices'))
    $onPort = $attached | Where-Object { $_ -match ('^' + $Serial + '\s') }
    if (-not (Test-Path -LiteralPath $AvdMarker -PathType Leaf)) {
        if ((Test-Path -LiteralPath $AvdIni) -or (Test-Path -LiteralPath $AvdFolder) -or
            (Test-Path -LiteralPath $AppMarker) -or $onPort) {
            throw "The dedicated QA port $Serial or files exist without an AVD ownership marker. Close the old QA emulator and move remaining QA AVD files and ownership markers to a backup folder before retrying."
        }
        if (-not (Test-Path -LiteralPath $AvdManager -PathType Leaf)) { throw "Missing Android tool: $AvdManager" }
        New-Item -ItemType Directory -Path $env:ANDROID_AVD_HOME -Force | Out-Null
        & {
            # avdmanager rejects a byte-order mark before its prompt response.
            $OutputEncoding = [Text.Encoding]::ASCII
            'no' | & $AvdManager create avd -n $Config.android.avd_name -k $Config.android.image -p $AvdFolder
        }
        if ($LASTEXITCODE -ne 0) { throw 'AVD creation failed. Verify Java and the configured Android system image.' }
        @{avd=$Config.android.avd_name; image=$Config.android.image; port=$Config.android.port; commit=$Config.fixture_id} |
            ConvertTo-Json | Set-Content -LiteralPath $AvdMarker -Encoding UTF8
    }
    Assert-DedicatedAvd
    if (-not $onPort) {
        if (-not (Test-Path -LiteralPath $Emulator -PathType Leaf)) { throw "Missing Android tool: $Emulator" }
        $arguments = @('-avd',$Config.android.avd_name,'-port',"$($Config.android.port)",
                       '-datadir',('"' + $AvdFolder + '"'),'-no-snapshot','-no-boot-anim')
        if (-not $ShowEmulator) { $arguments += '-no-window' }
        $style = if ($ShowEmulator) { 'Normal' } else { 'Hidden' }
        $log = Join-Path $LogsRoot "emulator-$(Get-Stamp)"
        $launch = @{FilePath=$Emulator; ArgumentList=$arguments; WindowStyle=$style;
            RedirectStandardOutput="$log.stdout.log"; RedirectStandardError="$log.stderr.log"}
        Start-Process @launch | Out-Null
    }
    $until = [DateTime]::UtcNow.AddMinutes(4)
    do {
        if ((Invoke-Checked $Adb @('devices')) | Where-Object { $_ -match ('^' + $Serial + '\s+device\s*$') }) {
            Assert-AndroidDevice
            if ((Invoke-Adb @('shell','getprop','sys.boot_completed')) -eq '1') { break }
        }
        Start-Sleep -Seconds 3
    } while ([DateTime]::UtcNow -lt $until)
    if ([DateTime]::UtcNow -ge $until) { throw 'Dedicated emulator did not start within four minutes.' }
    Invoke-Adb @('shell','cmd','connectivity','airplane-mode','enable') | Out-Null
    Invoke-Adb @('shell','svc','wifi','disable') | Out-Null
    Invoke-Adb @('shell','svc','data','disable') | Out-Null
    for ($i = 0; $i -lt 4; $i++) {
        try { Assert-AndroidOffline; return }
        catch { if ($i -eq 3) { throw }; Start-Sleep -Seconds 2 }
    }
}

function Get-AndroidPackages {
    @(Invoke-Adb @('shell','pm','list','packages','-3')) | Where-Object { $_ -match '^package:' }
}

function Assert-AndroidOwnedApp {
    Assert-AndroidDevice
    Assert-AndroidOffline
    $installed = @(Get-AndroidPackages)
    if ($installed.Count -ne 1 -or $installed[0] -ne "package:$Package" -or
        -not (Test-Path -LiteralPath $AppMarker -PathType Leaf)) {
        throw 'The dedicated AVD must contain only its registered Momentum debug app.'
    }
    $owner = Get-Content -LiteralPath $AppMarker -Raw | ConvertFrom-Json
    if ($owner.package -ne $Package -or $owner.token -notmatch '^[0-9a-f]{32}$' -or
        $owner.commit -ne $Config.fixture_id -or
        (Invoke-Adb @('shell',"run-as $Package cat files/momentum-local-qa.owner")) -ne $owner.token) {
        throw 'The installed app did not prove QA data ownership.'
    }
}

function Stop-QaAndroidApp {
    Assert-AndroidOwnedApp
    Invoke-Adb @('shell','am','force-stop',$Package) | Out-Null
}

function Test-AndroidDb {
    $result = Invoke-Adb @('shell',"run-as $Package sh -c 'if test -f app_flutter/$HiveName; then echo yes; else echo no; fi'")
    return $result -eq 'yes'
}

function Invoke-AdbBinary([string]$Operation, [string]$Path) {
    Assert-QaPath $Path
    Invoke-Checked python @((Join-Path $Root 'scripts/adb_binary.py'),$Adb,$Serial,$Operation,$Package,$Path)
}

function Save-AndroidBackup {
    Stop-QaAndroidApp
    if (-not (Test-AndroidDb)) { throw 'No Android QA database exists.' }
    $snapshot = Join-Path $AndroidState "android-$(Get-Stamp).hive"
    try {
        Invoke-AdbBinary read $snapshot
        return Save-RuntimeBackup android $snapshot
    } finally {
        if (Test-Path -LiteralPath $snapshot) { Remove-Item -LiteralPath $snapshot }
    }
}

function Set-AndroidDb([string]$Source, [switch]$Replace) {
    Assert-AndroidOwnedApp
    Assert-QaPath $Source
    if ((Test-AndroidDb) -and -not $Replace) {
        Write-Host 'Android QA database already exists and was preserved.'
        return
    }
    Stop-QaAndroidApp
    if (Test-AndroidDb) { [void](Save-AndroidBackup) }
    Invoke-Adb @('shell',"run-as $Package mkdir -p app_flutter") | Out-Null
    Invoke-AdbBinary write $Source
    $checksum = (Get-FileHash -LiteralPath $Source).Hash
    $remote = Invoke-Adb @('shell',"run-as $Package sha256sum app_flutter/tasksbox.qa-pending")
    if (($remote -split '\s+')[0] -ne $checksum) { throw 'Android database transfer checksum differs.' }
    Invoke-Adb @('shell',"run-as $Package mv -f app_flutter/tasksbox.qa-pending app_flutter/$HiveName") | Out-Null
}

function Register-QaAndroidApp([string]$Apk, [switch]$Reinstall) {
    Assert-AndroidDevice
    Assert-AndroidOffline
    $apkSha256 = (Get-FileHash -LiteralPath $Apk).Hash
    $installed = @(Get-AndroidPackages)
    if ($installed.Count -eq 0) {
        if (Test-Path -LiteralPath $AppMarker) { throw 'Ownership marker exists but its registered app is missing.' }
        Invoke-Adb @('install','--no-streaming',$Apk)
        $token = [guid]::NewGuid().ToString('N')
        if (Test-AndroidDb) { throw 'A fresh install unexpectedly contains a Hive database.' }
        Invoke-Adb @('shell',"run-as $Package mkdir -p files") | Out-Null
        Invoke-Adb @('shell',"run-as $Package sh -c 'echo $token > files/momentum-local-qa.owner'") | Out-Null
        @{token=$token; package=$Package; commit=$Config.fixture_id; apkSha256=$apkSha256} |
            ConvertTo-Json | Set-Content -LiteralPath $AppMarker -Encoding UTF8
    } else {
        Assert-AndroidOwnedApp
        $owner = Get-Content -LiteralPath $AppMarker -Raw | ConvertFrom-Json
        if ($Reinstall -or -not $owner.PSObject.Properties['apkSha256'] -or $owner.apkSha256 -ne $apkSha256) {
            if (Test-AndroidDb) { [void](Save-AndroidBackup) }
            Invoke-Adb @('install','--no-streaming','-r',$Apk)
            $owner | Add-Member -NotePropertyName apkSha256 -NotePropertyValue $apkSha256 -Force
            $owner | ConvertTo-Json | Set-Content -LiteralPath $AppMarker -Encoding UTF8
        }
    }
    Assert-AndroidOwnedApp
}

function Save-AndroidEvidence {
    Assert-AndroidOwnedApp
    $stamp = Get-Stamp
    $xml = Join-Path $ReportsRoot "android-ui-$stamp.xml"
    $tempXml = "/data/local/tmp/momentum-qa-ui-$([guid]::NewGuid().ToString('N')).xml"
    $packagePattern = 'package="' + [regex]::Escape($Package) + '"'
    $ui = $null
    $lastUiError = ''
    try {
        for ($attempt = 0; $attempt -lt 4; $attempt++) {
            try {
                Invoke-Adb @('shell','rm','-f',$tempXml) | Out-Null
                Invoke-Adb @('shell','uiautomator','dump',$tempXml) | Out-Null
                $ready = Invoke-Adb @('shell',"if test -s $tempXml; then echo ready; fi")
                if ($ready -ne 'ready') { throw 'Android UI Automator did not write a fresh dump.' }
                Invoke-Adb @('pull',$tempXml,$xml) | Out-Null
                $candidate = Get-Content -LiteralPath $xml -Raw
                if ($candidate -notmatch $packagePattern) { throw 'Momentum is not visible in the foreground.' }
                $ui = $candidate
                break
            } catch {
                $lastUiError = $_.Exception.Message
                if ($attempt -lt 3) { Start-Sleep -Seconds 2 }
            }
        }
    } finally {
        try { Invoke-Adb @('shell','rm','-f',$tempXml) | Out-Null }
        catch { Write-Verbose $_.Exception.Message }
    }
    if (-not $ui) { throw "Could not capture fresh Momentum Android evidence. $lastUiError" }
    $processId = Invoke-Adb @('shell',"pidof $Package")
    if ($processId -notmatch '^\d+$') { throw 'The expected Android app process is not running.' }
    $log = Join-Path $LogsRoot "android-app-$stamp.log"
    Invoke-Adb @('logcat','-d','--pid',"$processId",'-v','threadtime') |
        Set-Content -LiteralPath $log -Encoding UTF8
    $shot = Join-Path $ScreenshotsRoot "android-$stamp.png"
    Invoke-AdbBinary screenshot $shot
    if ($ui -match 'Momentum could not open or back up your database|Momentum storage') { throw 'Momentum reported a storage startup error.' }
    [xml]$tree = $ui
    $labels = $tree.SelectNodes('//node') | ForEach-Object { $_.GetAttribute('content-desc') -split '\r?\n'; $_.GetAttribute('text') -split '\r?\n' }
    $fixtureFile = Join-Path $FixtureRoot 'tasks.json'
    Assert-QaPath $fixtureFile
    $fixture = Get-Content -LiteralPath $fixtureFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $found = @($fixture | Where-Object { $labels -contains $_.task } | ForEach-Object { $_.task } | Select-Object -Unique)
    @{package=$Package; emulator=$Serial; isOffline=$true; foregroundConfirmed=$true;
        visibleSeedTitles=$found; screenshot=$shot; uiDump=$xml; log=$log} |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $ReportsRoot "android-launch-$stamp.json") -Encoding UTF8
    if ($found.Count -eq 0) {
        Write-Host 'Momentum is visible. No baseline title was visible on the current screen.'
    } else {
        Write-Host "Fixture UI verified: $($found -join ', ')"
    }
}

function Get-QaApk([switch]$Rebuild) {
    $artifact = Join-Path $AppRoot 'build/app/outputs/flutter-apk/app-safe-debug.apk'
    $marker = Join-Path $WorkspaceRoot 'android-apk.json'
    Assert-QaPath $marker
    $sourceId = Get-AppSourceId
    if ($Rebuild -or -not (Test-QaBuild $artifact $marker $sourceId)) {
        Write-Host 'Building the safe debug APK for Android QA. The first build may take several minutes.'
        Initialize-QaFlutterPackages
        Initialize-QaVoiceModel
        Invoke-Flutter (@('build','apk','--debug','--no-pub','--flavor','safe','--target','lib/main.dart') +
            $Defines) "android-build-$(Get-Stamp).log" | Out-Host
        Save-QaBuildProof $artifact $marker $sourceId
    }
    $aapt = Get-ChildItem -LiteralPath (Join-Path $Sdk 'build-tools') -Directory |
        Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'aapt.exe' } |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $aapt) { throw 'Android aapt.exe is missing.' }
    $badging = Invoke-Checked $aapt @('dump','badging',$artifact)
    if (-not ($badging | Where-Object { $_ -match ("^package: name='" + [regex]::Escape($Package) + "' ") }) -or
        -not ($badging | Where-Object { $_ -match '^application-debuggable$' })) {
        throw 'Expected only a debuggable APK for the QA package.'
    }
    return $artifact
}
