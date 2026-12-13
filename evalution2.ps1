<#
.SYNOPSIS
  Read-only diagnostic for Momentum Android APK updates on Windows PowerShell 5.1+.
.DESCRIPTION
  No install, uninstall, data clearing, signing-key generation, Git checkout/pull,
  Flutter build, or application database export. Pulls APK to a temporary directory
  for inspection and optionally creates a separate copy of the installed base APK.
  A matching debug key is tested by generating a disposable certificate request.
  The report includes public certificate fingerprints, not passwords/private keys.
.EXAMPLE
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\evaluation.ps1
.EXAMPLE
  .\evaluation.ps1 -AdditionalSearchRoot 'D:\Backup','E:\OldPC'
.EXAMPLE
  .\evaluation.ps1 -SearchAllDrives
#>
[CmdletBinding()]
param(
    [string]$RepositoryRoot,
    [string]$SdkRoot,
    [string]$JdkRoot,
    [string]$DeviceSerial,
    [string[]]$AdditionalSearchRoot = @(),
    [switch]$SearchAllDrives,
    [switch]$KeepInstalledApk,
    [switch]$KnownKeysOnly
)

$ErrorActionPreference = 'Stop'
$package = 'com.example.momentum'
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$reportDir = Join-Path $env:USERPROFILE 'Momentum-Evaluation'
New-Item -ItemType Directory -Path $reportDir -Force | Out-Null
$report = Join-Path $reportDir "evaluation-$stamp.txt"
$tempDir = Join-Path ([IO.Path]::GetTempPath()) ("momentum-eval-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempDir | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
$script:installedSigner = $null
$script:installedVersion = $null
$script:deviceArgs = @()
$script:adb = $null
$script:signer = $null
$script:aapt = $null
$script:keytool = $null
$script:git = $null
$script:candidates = @{}
$script:scanErrors = 0
$script:scanDirs = 0
$script:usable = @()
$script:matching = @()
$script:readable = 0
$script:apkMatches = 0
$script:dataAccess = 'NOT VERIFIED'
$script:hiveFound = $false
$script:oldJava = $env:JAVA_HOME
$script:oldPath = $env:Path

function Log([string]$Message) {
    # Redact the current user's home, and explicitly selected device serial.
    if ($env:USERPROFILE) {
        $Message = [regex]::Replace($Message, [regex]::Escape($env:USERPROFILE), '%USERPROFILE%', 'IgnoreCase')
    }
    if ($script:deviceArgs.Count -ge 2 -and $script:deviceArgs[1]) {
        $Message = $Message.Replace([string]$script:deviceArgs[1], '<DEVICE>')
    }
    [IO.File]::AppendAllText($report, $Message + [Environment]::NewLine, $utf8)
    Write-Host $Message
}
function Section([string]$Name) { Log ''; Log ('========== ' + $Name + ' ==========') }
function Run-Native {
    param([string]$Exe, [string[]]$Arguments)
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        # Native commands set the global automatic variable. Do not shadow it
        # with a local $LASTEXITCODE assignment inside this function.
        $global:LASTEXITCODE = $null
        $raw = @(& $Exe @Arguments 2>&1)
        $code = $global:LASTEXITCODE
        $lines = @($raw | ForEach-Object { $_.ToString() })
        if ($null -eq $code) {
            Log "  Native execution could not be confirmed: $([IO.Path]::GetFileName($Exe))"
            return [pscustomobject]@{ Code = $null; Lines = $lines; Text = ($lines -join "`n") }
        }
        return [pscustomobject]@{ Code = [int]$code; Lines = $lines; Text = ($lines -join "`n") }
    } catch {
        Log "  Native execution exception: $([IO.Path]::GetFileName($Exe)); $($_.Exception.GetType().Name); $($_.FullyQualifiedErrorId)"
        return [pscustomobject]@{ Code = $null; Lines = @(); Text = '' }
    } finally { $ErrorActionPreference = $previous }
}
function Log-NativeFailure([object]$Result, [string]$Tool) {
    if ($null -eq $Result.Code) { Log "  ${Tool}: EXECUTION NOT VERIFIED"; return }
    Log "  ${Tool}: exit=$($Result.Code)"
    # Classify known failures without echoing raw output or credentials.
    $patterns = @{
        'password was incorrect|password was tampered|password was incorrect|keystore was tampered' = 'Keystore password rejected or integrity check failed.'
        'Cannot recover key|UnrecoverableKeyException' = 'Private key could not be unlocked.'
        'Invalid keystore format|Unrecognized keystore format' = 'Keystore format not recognized.'
        'not a git repository' = 'Directory is not recognized as a Git repository.'
        'dubious ownership' = 'Git rejected repository ownership (safe.directory).'
        'unauthorized' = 'ADB device authorization missing.'
        'no devices/emulators found|device not found' = 'ADB did not find the requested device.'
        'cannot connect|failed to start daemon|cannot bind|could not install' = 'ADB connection or server failure.'
        'not debuggable' = 'Application is not debuggable.'
    }
    foreach ($pattern in $patterns.Keys) { if ($Result.Text -match $pattern) { Log "  $($patterns[$pattern])" } }
}
function Find-Application([string]$Name) {
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
}
function Existing-File([string]$Path) {
    if ($Path -and (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction SilentlyContinue)) { return $true }
    return $false
}
function Add-Candidate([string]$Path) {
    if (-not (Existing-File $Path)) { return }
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($item.Length -le 0 -or $item.Name -match '\.(lock|lnk)$') { return }
        if ($item.Name -eq 'general.keystore' -and $item.FullName -match '\\OneDrive\\logs\\') { return }
        $script:candidates[$item.FullName] = $item
    } catch { $script:scanErrors++ }
}
function Scan-Keys([string]$Root) {
    if (-not $Root -or -not (Test-Path -LiteralPath $Root -PathType Container -ErrorAction SilentlyContinue)) { return }
    Log "Searching: $Root"
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try {
            $entry = Get-Item -LiteralPath $dir -Force -ErrorAction Stop
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            $children = Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop
            $script:scanDirs++
            foreach ($child in $children) {
                if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                if ($child.PSIsContainer) {
                    if ($child.Name -in @('.git','$Recycle.Bin','System Volume Information')) { continue }
                    $stack.Push($child.FullName)
                } elseif ($child.Name -match '(?i)\.(keystore|jks|p12|pfx)(\..+)?$' -and $child.Name -notmatch '\.(lock|lnk)$') {
                    Add-Candidate $child.FullName
                }
            }
        } catch { $script:scanErrors++ }
        if (($script:scanDirs % 5000) -eq 0 -and $script:scanDirs -gt 0) {
            Write-Progress -Activity 'Searching for keystore candidates' -Status "$($script:scanDirs) directories visited; $($script:candidates.Count) candidates"
        }
    }
    Write-Progress -Activity 'Searching for keystore candidates' -Completed
}
function Get-ApkInfo([string]$Path, [string]$Label) {
    $result = [pscustomobject]@{ Package = $null; Version = $null; Name = $null; Signer = $null; Verified = $false; MinSdk = $null; Abis = $null; Debuggable = $false; SignerCount = 0 }
    Log "$Label : $Path"
    if ($script:signer) {
        $sig = Run-Native $script:signer @('verify','--verbose','--print-certs',$Path)
        $matches = [regex]::Matches($sig.Text, '(?im)^Signer #\d+ certificate SHA-256 digest:\s*([0-9a-f]{64})\s*$')
        $result.SignerCount = $matches.Count
        if ($sig.Code -eq 0 -and $matches.Count -eq 1) {
            $result.Signer = $matches[0].Groups[1].Value.ToUpperInvariant()
            $result.Verified = $true
            Log "  Certificate SHA256: $($result.Signer)"
        } else { Log "  Signature verification: NOT VERIFIED (exit=$($sig.Code), signer count=$($matches.Count))"; Log-NativeFailure $sig 'apksigner' }
        foreach ($m in $matches) { if ($matches.Count -gt 1) { Log "  Signer: $($m.Groups[1].Value)" } }
        foreach ($line in $sig.Lines) { if ($line -match '^Verified using v\d') { Log "  $line" } }
    } else { Log '  Signature verification: BLOCKED (apksigner missing)' }
    if ($script:aapt) {
        $meta = Run-Native $script:aapt @('dump','badging',$Path)
        if ($meta.Code -eq 0) {
            $m = [regex]::Match($meta.Text, "(?m)^package: name='([^']+)' versionCode='(\d+)' versionName='([^']*)'")
            if ($m.Success) {
                $result.Package = $m.Groups[1].Value
                $result.Version = [long]$m.Groups[2].Value
                $result.Name = $m.Groups[3].Value
                Log "  Package=$($result.Package); versionCode=$($result.Version); versionName=$($result.Name)"
            }
            $m = [regex]::Match($meta.Text, "(?m)^sdkVersion:'(\d+)'")
            if ($m.Success) { $result.MinSdk = [int]$m.Groups[1].Value; Log "  minSdk=$($result.MinSdk)" }
            $m = [regex]::Match($meta.Text, '(?m)^native-code:\s*(.+)$')
            if ($m.Success) { $result.Abis = $m.Groups[1].Value.Trim(); Log "  native-code=$($result.Abis)" }
            $result.Debuggable = $meta.Text -match '(?m)^application-debuggable\s*$'
            Log "  APK debuggable flag=$($result.Debuggable)"
        } else { Log "  APK metadata: NOT VERIFIED (aapt exit=$($meta.Code))" }
    } else { Log '  APK metadata: BLOCKED (aapt missing)' }
    return $result
}

try {
    Section '1. Evaluation scope'
    Log "Date: $(Get-Date -Format o)"
    Log "PowerShell: $($PSVersionTable.PSVersion)"
    Log "Windows: $([Environment]::OSVersion.VersionString)"
    Log "Package: $package"
    Log 'Diagnostic only. No APK installation, application data modification or key generation.'
    Log 'No personal task records, credential files or private key bytes are collected.'
    Log 'Diagnostic revision: 2 (native exit-code handling corrected)'
    $probeExe = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $probe0 = Run-Native $probeExe @('/d','/c','exit 0')
    $probe7 = Run-Native $probeExe @('/d','/c','exit 7')
    Log "Native runner self-test: expected 0/7; actual $($probe0.Code)/$($probe7.Code)"
    if ($probe0.Code -ne 0 -or $probe7.Code -ne 7) {
        throw 'Native command runner self-test failed; subsequent results would be unreliable.'
    }

    Section '2. Development tools'
    if (-not $RepositoryRoot) {
        $roots = @((Get-Location).Path, $PSScriptRoot, (Split-Path -Parent $PSScriptRoot), (Join-Path $env:USERPROFILE 'repos\Bubble-Time-Progress-App-Flutter-'))
        $RepositoryRoot = $roots | Where-Object { $_ -and (Existing-File (Join-Path $_ 'pubspec.yaml')) -and (Test-Path (Join-Path $_ 'android') -PathType Container) } | Select-Object -First 1
    }
    if ($RepositoryRoot -and (Existing-File (Join-Path $RepositoryRoot 'pubspec.yaml'))) {
        $RepositoryRoot = (Resolve-Path -LiteralPath $RepositoryRoot).Path
        Log "Repository: $RepositoryRoot"
    } else { Log 'Repository: NOT FOUND (use -RepositoryRoot)'; $RepositoryRoot = $null }

    if (-not $SdkRoot) {
        $sdkCandidates = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path $env:LOCALAPPDATA 'Android\Sdk'))
        $SdkRoot = $sdkCandidates | Where-Object { $_ -and (Existing-File (Join-Path $_ 'platform-tools\adb.exe')) } | Select-Object -First 1
    }
    if ($SdkRoot) {
        Log "Android SDK: $SdkRoot"
        $script:adb = Join-Path $SdkRoot 'platform-tools\adb.exe'
        if (-not (Existing-File $script:adb)) { $script:adb = $null }
        $toolsDir = Join-Path $SdkRoot 'build-tools'
        if (Test-Path -LiteralPath $toolsDir -PathType Container) {
            $bt = Get-ChildItem -LiteralPath $toolsDir -Directory | Where-Object { $_.Name -match '^\d+\.\d+\.\d+$' -and (Existing-File (Join-Path $_.FullName 'apksigner.bat')) } | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
            if ($bt) {
                $script:signer = Join-Path $bt.FullName 'apksigner.bat'
                $script:aapt = Join-Path $bt.FullName 'aapt.exe'
                if (-not (Existing-File $script:aapt)) { $script:aapt = $null }
                Log "Build Tools: $($bt.Name)"
            }
        }
    } else { Log 'Android SDK: NOT FOUND' }
    if (-not $script:adb) { $script:adb = Find-Application 'adb.exe' }
    if (-not $script:signer) { $script:signer = Find-Application 'apksigner.bat' }
    if (-not $script:aapt) { $script:aapt = Find-Application 'aapt.exe' }
    if (-not $JdkRoot) {
        $javaCandidates = @($env:FLUTTER_JDK_DIR, $env:JAVA_HOME, 'C:\Program Files\Android\Android Studio\jbr')
        $JdkRoot = $javaCandidates | Where-Object { $_ -and (Existing-File (Join-Path $_ 'bin\keytool.exe')) -and (Existing-File (Join-Path $_ 'bin\java.exe')) } | Select-Object -First 1
    }
    if ($JdkRoot -and (Existing-File (Join-Path $JdkRoot 'bin\keytool.exe')) -and (Existing-File (Join-Path $JdkRoot 'bin\java.exe'))) {
        $script:keytool = Join-Path $JdkRoot 'bin\keytool.exe'
        $env:JAVA_HOME = $JdkRoot
        $env:Path = (Join-Path $JdkRoot 'bin') + ';' + $env:Path
        Log "JDK: $JdkRoot (temporary process selection only)"
    } else { $script:keytool = Find-Application 'keytool.exe' }
    $java = Find-Application 'java.exe'
    if ($java) { $r = Run-Native $java @('-version'); foreach ($line in $r.Lines) { if ($line -match '^(java|openjdk|OpenJDK|Java\(TM\))') { Log $line } } }
    else { Log 'Java: NOT FOUND' }
    Log "keytool: $script:keytool"
    Log "adb: $script:adb"
    Log "apksigner: $script:signer"
    Log "aapt: $script:aapt"
    $flutter = Find-Application 'flutter.bat'
    if (-not $flutter -and (Existing-File 'C:\development\flutter\bin\flutter.bat')) { $flutter = 'C:\development\flutter\bin\flutter.bat' }
    if ($flutter) {
        Log "Flutter executable: $flutter"
        # Read SDK version metadata rather than running flutter (which may initialize caches).
        $flutterRoot = Split-Path -Parent (Split-Path -Parent $flutter)
        $versionFile = Join-Path $flutterRoot 'bin\cache\flutter.version.json'
        if (Existing-File $versionFile) {
            try { $v = Get-Content -LiteralPath $versionFile -Raw | ConvertFrom-Json; Log "Flutter=$($v.frameworkVersion); Dart=$($v.dartSdkVersion); channel=$($v.channel)" } catch { Log 'Flutter version metadata unreadable.' }
        } else { Log 'Flutter cached version metadata unavailable.' }
    } else { Log 'Flutter: NOT FOUND' }

    Section '3. Local Git and Android configuration'
    $script:git = Find-Application 'git.exe'
    if ($RepositoryRoot) {
        if ($script:git) {
            foreach ($ref in @('HEAD','main','master','origin/main','origin/master')) {
                $r = Run-Native $script:git @('-C',$RepositoryRoot,'rev-parse','--verify',$ref)
                if ($r.Code -eq 0 -and $r.Text.Trim() -match '^[a-f0-9]{40}$') { Log "$ref : $($r.Text)" } else { Log "$ref : unavailable"; Log-NativeFailure $r 'git' }
            }
            $r = Run-Native $script:git @('-C',$RepositoryRoot,'branch','--show-current')
            if ($r.Code -eq 0) { Log "Current branch: $($r.Text)" }
            $r = Run-Native $script:git @('-C',$RepositoryRoot,'status','--porcelain','--untracked-files=no')
            if ($r.Code -eq 0) { Log "Tracked working-tree changes: $($r.Lines.Count) (filenames omitted)" }
            $r = Run-Native $script:git @('-C',$RepositoryRoot,'rev-list','--left-right','--count','origin/main...origin/master')
            if ($r.Code -eq 0) { Log "origin/main-only, origin/master-only commit counts: $($r.Text)" }
            $r = Run-Native $script:git @('-C',$RepositoryRoot,'log','--all','--full-history','--format=','--name-only','--','*.keystore','*.jks','*.p12','*.pfx','**/key.properties','key.properties')
            if ($r.Code -eq 0) {
                $history = @($r.Lines | Where-Object { $_.Trim() } | Sort-Object -Unique)
                Log "Historical signing-related tracked paths: $($history.Count) (contents not read)"
                foreach ($line in $history) { Log "  $line" }
            }
        }
        $configs = @(
            @{ Path='pubspec.yaml'; Pattern='^\s*version:\s*[0-9]' },
            @{ Path='android\app\build.gradle.kts'; Pattern='^\s*(namespace|applicationId|applicationIdSuffix|versionCode|versionName|compileSdk|minSdk|targetSdk|signingConfig|sourceCompatibility|targetCompatibility|jvmTarget)\b|^\s*create\("safe"\)|MOMENTUM_ANDROID_DEBUG_KEYSTORE' },
            @{ Path='android\settings.gradle.kts'; Pattern='id\("(?:com.android.application|org.jetbrains.kotlin.android)"\)\s+version' },
            @{ Path='android\gradle.properties'; Pattern='^android\.(builtInKotlin|newDsl|useAndroidX)=' },
            @{ Path='android\gradle\wrapper\gradle-wrapper.properties'; Pattern='^distributionUrl=.*gradle-[0-9.]+-' }
        )
        foreach ($config in $configs) {
            $file = Join-Path $RepositoryRoot $config.Path
            if (Existing-File $file) {
                Log "File: $($config.Path)"
                foreach ($line in (Select-String -LiteralPath $file -Pattern $config.Pattern)) {
                    # Never echo arbitrary signing expressions or URLs with embedded credentials.
                    $safe = $line.Line.Trim()
                    if ($safe -match '(?i)password|secret|token|https?[^\s]*@') { continue }
                    Log "  $($line.LineNumber): $safe"
                }
            }
        }
        foreach ($relative in @('activate.ps1','script\activate.ps1','script\AndroidBuild.psm1','android\key.properties','android\gradlew.bat')) {
            Log "$relative exists: $(Existing-File (Join-Path $RepositoryRoot $relative))"
        }
        foreach ($name in @('encoder.int8.onnx','decoder.int8.onnx','tokens.txt')) {
            $path = Join-Path $RepositoryRoot "assets\offline_voice\$name"
            Log "Offline voice asset $name exists: $(Existing-File $path)"
        }
    } else { Log 'Local configuration inspection: BLOCKED' }

    Section '4. Samsung / Android device and installed APK'
    if ($script:adb) {
        $r = Run-Native $script:adb @('devices','-l')
        $devices = @()
        foreach ($line in $r.Lines) {
            if ($line -match '^(\S+)\s+(device|unauthorized|offline|recovery|sideload)(?:\s|$)') {
                $devices += [pscustomobject]@{ Serial=$Matches[1]; State=$Matches[2] }
            }
        }
        Log "ADB exit=$($r.Code); devices found=$($devices.Count)"
        if ($r.Code -ne 0) { Log-NativeFailure $r 'adb' }
        foreach ($d in $devices) { Log "  Device state=$($d.State); emulator=$($d.Serial -like 'emulator-*')" }
        $selected = $null
        if ($DeviceSerial) { $selected = $devices | Where-Object { $_.Serial -eq $DeviceSerial -and $_.State -eq 'device' } | Select-Object -First 1 }
        elseif ($devices.Count -eq 1 -and $devices[0].State -eq 'device' -and $devices[0].Serial -notlike 'emulator-*') { $selected = $devices[0] }
        if (-not $selected) { Log 'DEVICE BLOCKED: connect exactly one authorized physical phone, or specify -DeviceSerial locally. Continuing local checks.' }
        else {
            $script:deviceArgs = @('-s',$selected.Serial)
            foreach ($prop in @('ro.build.version.release','ro.build.version.sdk','ro.product.cpu.abilist')) {
                $r = Run-Native $script:adb ($script:deviceArgs + @('shell','getprop',$prop))
                if ($r.Code -eq 0) { Log "$prop : $($r.Text.Trim())" }
            }
            $r = Run-Native $script:adb ($script:deviceArgs + @('shell','dumpsys','package',$package))
            foreach ($line in $r.Lines) {
                if ($line -match '^\s*(versionCode=\d+|versionName=|pkgFlags=\[|flags=\[)') { Log "  $($line.Trim())" }
            }
            $m = [regex]::Match($r.Text,'(?m)^\s*versionCode=(\d+)')
            if ($m.Success) { $script:installedVersion = [long]$m.Groups[1].Value }
            $paths = Run-Native $script:adb ($script:deviceArgs + @('shell','pm','path',$package))
            $base = @($paths.Lines | Where-Object { $_ -match '^package:.+/base\.apk\s*$' })
            $splitCount = @($paths.Lines | Where-Object { $_ -match '^package:' }).Count
            Log "Installed APK paths found: $splitCount (base + possible splits)"
            if ($paths.Code -eq 0 -and $base.Count -eq 1) {
                $installed = Join-Path $tempDir 'installed-base.apk'
                $remote = ($base[0] -replace '^package:','').Trim()
                $pull = Run-Native $script:adb ($script:deviceArgs + @('pull',$remote,$installed))
                if ($pull.Code -eq 0 -and (Existing-File $installed)) {
                    $info = Get-ApkInfo $installed 'Installed base APK'
                    $script:installedSigner = $info.Signer
                    if ($null -eq $script:installedVersion) { $script:installedVersion = $info.Version }
                    if ($null -ne $info.Version -and $info.Version -ne $script:installedVersion) { Log 'WARNING: APK and package manager version disagree.' }
                    if ($KeepInstalledApk) {
                        $saved = Join-Path $reportDir "installed-base-$stamp.apk"
                        Copy-Item -LiteralPath $installed -Destination $saved
                        Log "Separate private APK copy saved: $saved (not an app data backup; do not upload)"
                    }
                } else { Log "Installed APK pull failed (exit=$($pull.Code))." }
            } else { Log 'Installed base APK unavailable; check package ID or Android user.' }
            $access = Run-Native $script:adb ($script:deviceArgs + @('shell','run-as',$package,'id'))
            if ($access.Code -eq 0 -and $access.Text -match 'uid=') {
                $script:dataAccess = 'AVAILABLE (run-as)'
                $file = Run-Native $script:adb ($script:deviceArgs + @('shell','run-as',$package,'stat','-c','%s','app_flutter/tasksbox.hive'))
                if ($file.Code -eq 0 -and $file.Text.Trim() -match '^\d+$') {
                    $script:hiveFound = $true
                    Log "Hive tasksbox.hive: FOUND, size=$($file.Text.Trim()) bytes (no contents read)"
                } else { Log 'Hive file at expected path: NOT VERIFIED (may be elsewhere)' }
            } elseif ($access.Text -match 'not debuggable') { $script:dataAccess = 'BLOCKED (package not debuggable)' }
            else { $script:dataAccess = "NOT VERIFIED (run-as exit=$($access.Code))" }
            Log "Authorized app-data access: $script:dataAccess"
        }
    } else { Log 'Device inspection: BLOCKED (adb not found)' }

    Section '5. Search for existing signing keys'
    Add-Candidate (Join-Path $env:USERPROFILE '.android\debug.keystore')
    Add-Candidate 'C:\development\flutter\engine\src\flutter\testing\android\native_activity\debug.keystore'
    if ($flutter) { Add-Candidate (Join-Path $flutterRoot 'engine\src\flutter\testing\android\native_activity\debug.keystore') }
    $shortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Recent\debug.keystore.lnk'
    if (Existing-File $shortcut) {
        try {
            $shell = New-Object -ComObject WScript.Shell
            $link = $shell.CreateShortcut($shortcut)
            Log "Recent shortcut target: $($link.TargetPath)"
            Log "Recent shortcut target exists: $(Existing-File $link.TargetPath)"
            Add-Candidate $link.TargetPath
        } catch { Log 'Recent shortcut could not be resolved.' }
    }
    $searchRoots = @((Join-Path $env:USERPROFILE '.android'),(Join-Path $env:USERPROFILE 'repos'),(Join-Path $env:USERPROFILE 'Documents'),(Join-Path $env:USERPROFILE 'Downloads'),(Join-Path $env:USERPROFILE 'Desktop'),'C:\Windows.old\Users','D:\Backup','E:\Backup')
    if ($RepositoryRoot) { $searchRoots += $RepositoryRoot }
    $searchRoots += $AdditionalSearchRoot
    if ($SearchAllDrives) { $searchRoots = @(Get-PSDrive -PSProvider FileSystem | Select-Object -ExpandProperty Root) + $AdditionalSearchRoot }
    if ($KnownKeysOnly -and -not $SearchAllDrives) {
        Log 'Quick mode: checking known candidates and explicitly supplied additional roots.'
        $searchRoots = $AdditionalSearchRoot
    }
    foreach ($root in ($searchRoots | Where-Object { $_ } | Sort-Object -Unique)) { Scan-Keys $root }
    Log "Directories scanned=$script:scanDirs; inaccessible/skipped errors=$script:scanErrors; candidates=$($script:candidates.Count)"
    Log 'Reparse points, cloud placeholders behind reparse points, archives and inaccessible paths may not be searched.'
    Log 'Candidate checks use only the standard Android debug password. Other passwords are not requested or guessed.'

    Section '6. Candidate signing certificate and private-key check'
    foreach ($item in ($script:candidates.Values | Sort-Object FullName)) {
        Log "Candidate: $($item.FullName)"
        Log "  Bytes=$($item.Length); lastWrite=$($item.LastWriteTime.ToString('o'))"
        if (-not $script:keytool) { Log '  BLOCKED: keytool unavailable'; continue }
        $r = Run-Native $script:keytool @('-J-Duser.language=en','-J-Duser.country=US','-list','-v','-keystore',$item.FullName,'-storepass','android')
        if ($r.Code -ne 0) { Log '  READ NOT VERIFIED'; Log-NativeFailure $r 'keytool'; continue }
        $script:readable++
        $blocks = [regex]::Split($r.Text,'(?m)(?=^Alias name:)')
        $found = $false
        foreach ($block in $blocks) {
            $alias = [regex]::Match($block,'(?m)^Alias name:\s*(.+?)\s*$')
            $sha = [regex]::Match($block,'(?m)^\s*SHA256:\s*([0-9a-fA-F:]+)\s*$')
            if (-not $alias.Success -or -not $sha.Success) { continue }
            $fp = $sha.Groups[1].Value.Replace(':','').ToUpperInvariant()
            if ($fp -notmatch '^[0-9A-F]{64}$') { continue }
            $found = $true
            $name = $alias.Groups[1].Value.Trim()
            $private = $block -match '(?m)^Entry type:\s*PrivateKeyEntry\s*$'
            Log "  Alias=$name; PrivateKeyEntry=$private; SHA256=$fp"
            if (-not $script:installedSigner) { Log '  Match: NOT VERIFIED (installed certificate unavailable)'; continue }
            if ($fp -ne $script:installedSigner) { Log '  Match: MISMATCH'; continue }
            $script:matching += $item.FullName
            if (-not $private) { Log '  MATCH but no private-key entry'; continue }
            # certreq uses the existing private key to sign a temporary CSR, without changing the keystore.
            $csr = Join-Path $tempDir ([guid]::NewGuid().ToString('N') + '.csr')
            $probe = Run-Native $script:keytool @('-J-Duser.language=en','-certreq','-alias',$name,'-keystore',$item.FullName,'-storepass','android','-keypass','android','-file',$csr)
            if ($probe.Code -eq 0 -and (Existing-File $csr)) {
                $script:usable += $item.FullName
                Log '  MATCH - PRIVATE KEY USABLE (certificate request created)'
                if ($item.FullName -match '\\flutter\\engine\\|\\Templates\\|\\Pub\\Cache\\') { Log '  WARNING: candidate appears to be a distributed test/template key; not suitable for secure long-term signing.' }
            } else { Log '  MATCH - private key use NOT VERIFIED (different key password or key access problem possible)' }
        }
        if (-not $found) { Log '  No parseable alias/certificate found.' }
    }

    Section '7. Existing locally built APKs (no build performed)'
    if ($RepositoryRoot) {
        $apkDir = Join-Path $RepositoryRoot 'build\app\outputs\flutter-apk'
        if (Test-Path -LiteralPath $apkDir -PathType Container) {
            $apks = @(Get-ChildItem -LiteralPath $apkDir -File -Filter '*.apk')
            Log "APK count: $($apks.Count)"
            foreach ($apk in $apks) {
                $info = Get-ApkInfo $apk.FullName 'Local APK'
                $packageMatch = $info.Package -eq $package
                if ($info.Package) { Log "  Expected package match: $packageMatch" }
                if ($info.Signer -and $script:installedSigner) {
                    $same = $info.Signer -eq $script:installedSigner
                    Log "  Installed certificate exact match: $same"
                    if ($same -and $packageMatch -and $null -ne $info.Version -and $null -ne $script:installedVersion -and $info.Version -gt $script:installedVersion) { $script:apkMatches++; Log '  Package/signature/higher version gate: PASS (migration and device compatibility still unverified)' }
                } else { Log '  Installed certificate match: NOT VERIFIED' }
                if ($null -ne $info.Version -and $null -ne $script:installedVersion) { Log "  Version comparison: installed=$script:installedVersion; APK=$($info.Version); strictly higher=$($info.Version -gt $script:installedVersion)" }
            }
        } else { Log 'Local APK directory not found.' }
    } else { Log 'Local APK check: BLOCKED (repository not found)' }

    Section '8. Summary / recommended next action'
    Log "Installed signing certificate: $script:installedSigner"
    Log "Installed version code: $script:installedVersion"
    Log "Keystores readable with standard debug password: $script:readable"
    Log "Exact certificate matches: $(@($script:matching | Sort-Object -Unique).Count)"
    Log "Matching usable private-key files: $(@($script:usable | Sort-Object -Unique).Count)"
    foreach ($path in ($script:usable | Sort-Object -Unique)) { Log "  USABLE: $path" }
    Log "Local APKs passing package/signature/higher-version checks: $script:apkMatches"
    Log "Authorized app-data access: $script:dataAccess"
    Log "Expected Hive file found: $script:hiveFound"
    if (-not $script:installedSigner) { Log 'NEXT: resolve ADB/device or apksigner problem, then rerun to obtain installed certificate.' }
    elseif ($script:usable.Count -gt 0) { Log 'NEXT: preserve the matching keystore securely; verify backup and Hive migrations before building/installing.' }
    elseif ($script:matching.Count -gt 0) { Log 'NEXT: matching certificate found but private-key access is unverified; recover the correct key password or private-key backup.' }
    elseif ($script:hiveFound) { Log 'NEXT: no verified signing key match. Explore a verified authorized Hive backup and migration; keep app installed.' }
    else { Log 'NEXT: search original Windows/drive backups or custom-password signing keys; retain existing app unchanged.' }
    Log 'A certificate mismatch is not a proof that all recovery options are exhausted. Signing rotation/lineage was not evaluated.'
    Log 'No data backup, installation, application migration or regression test was performed.'
} catch {
    # Avoid printing raw exception details that could contain private local information.
    Log "UNEXPECTED ERROR: $($_.Exception.GetType().Name), script line $($_.InvocationInfo.ScriptLineNumber). Some checks may be incomplete."
    if ($_.Exception.Message -eq 'Native command runner self-test failed; subsequent results would be unreliable.') { Log $_.Exception.Message }
} finally {
    $env:JAVA_HOME = $script:oldJava
    $env:Path = $script:oldPath
    if (Test-Path -LiteralPath $tempDir -PathType Container) { Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue }
    Log ''
    Log 'END OF EVALUATION'
    Write-Host "`nShare only this text report after reviewing it: $report" -ForegroundColor Green
}
