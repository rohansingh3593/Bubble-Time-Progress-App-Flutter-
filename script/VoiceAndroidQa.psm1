Set-StrictMode -Version Latest

$developmentPackage = 'com.example.momentum.dev'
$releasePackage = 'com.example.momentum'

function Get-VoiceEmulatorIdentity($Adb, $Serial) {
    if ($Serial -cnotmatch '^emulator-[0-9]+$') {
        throw 'An explicit emulator serial is required for Android QA.'
    }
    $row = @(& $Adb devices -l | Where-Object { $_ -and $_ -cnotmatch '^List of devices attached\s*$' })
    if ($LASTEXITCODE -ne 0 -or $row.Count -ne 1 -or
        $row[0] -cnotmatch ('^' + [regex]::Escape($Serial) + '\s+device\s+')) {
        throw 'The selected emulator transport could not be verified.'
    }
    if ($row[0] -cnotmatch '\btransport_id:([1-9][0-9]*)\s*$') { throw 'Invalid emulator transport.' }
    $transport = $Matches[1]
    $qemu = (& $Adb -t $transport shell getprop ro.boot.qemu | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $qemu -cne '1') {
        throw 'The selected device did not identify as an emulator.'
    }
    $name = @(& $Adb -s $Serial emu avd name |
        ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($LASTEXITCODE -ne 0 -or $name.Count -ne 2 -or
        $name[0] -cnotmatch '^[A-Za-z0-9_.-]+$' -or $name[1] -cne 'OK') {
        throw 'The selected AVD identity could not be verified.'
    }
    [pscustomobject]@{ Serial = $Serial; Transport = $transport; Name = $name[0].Trim() }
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
    $play = $env:MOMENTUM_PLAY_APPLICATION_ID
    if ($play -and ($play -cnotmatch '\A[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+\z' -or
        $play -ceq $developmentPackage)) { throw 'Invalid or colliding Play application ID.' }

    # A disposable AVD must have a single owner. Never switch or modify profiles.
    $users = @(& $Adb -t $Device.Transport shell pm list users | Where-Object { $_ -and $_ -notmatch '^\s*Users:\s*$' })
    if ($LASTEXITCODE -ne 0 -or $users.Count -ne 1 -or $users[0] -cnotmatch '^\s*UserInfo\{0:') {
        throw 'Use a disposable emulator with a single verified profile.'
    }
    $packages = @(& $Adb -t $Device.Transport shell pm list packages -u --user 0)
    if ($LASTEXITCODE -ne 0 -or $packages.Count -eq 0 -or
        @($packages | Where-Object { $_ -cnotmatch '^package:[A-Za-z0-9_.]+$' }).Count -gt 0 -or
        @($packages | Sort-Object -CaseSensitive -Unique).Count -ne $packages.Count) {
        throw 'Android package inventory could not be verified.'
    }
    foreach ($line in $packages) {
        $id = $line.Substring(8)
        if ($id -ceq $developmentPackage) { continue }
        if ($id -ceq $releasePackage -or $id.StartsWith("$releasePackage.", [StringComparison]::Ordinal) -or
            ($play -and ($id -ceq $play -or $id.StartsWith("$play.", [StringComparison]::Ordinal)))) {
            throw 'Protected Momentum package found. Use an empty disposable emulator.'
        }
    }
    # Persist only the verdict. Names, AVD IDs, paths and package inventory stay in memory.
    Assert-VoiceEmulator $Adb $Device
    $installed = @(& $Adb -t $Device.Transport shell pm list packages --user 0 $developmentPackage)
    if ($LASTEXITCODE -ne 0 -or $installed.Count -gt 1 -or
        ($installed.Count -eq 1 -and $installed[0] -cne "package:$developmentPackage")) {
        throw 'Ambiguous development installation.'
    }
    @('Protected packages absent', "Development package present: $($installed.Count -eq 1)") |
        Set-Content -LiteralPath $Path -Encoding UTF8 -ErrorAction Stop
    [pscustomobject]@{ HasDevelopment = $installed.Count -eq 1 }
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
    $null = Save-VoicePackageInventory $Adb $Device "$InventoryPrefix-before.txt"
    Write-Host 'Android QA preflight verified the isolated application ID.'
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
            $result = & $InvokeLogged $Adb @('-t', $Device.Transport, 'install', '-r', $Apk)
        }
    } finally {
        $after = Save-VoicePackageInventory $Adb $Device "$InventoryPrefix-after.txt"
        Write-Host 'Android QA post-check verified that protected packages remain absent.'
    }
    if ($null -eq $result -or ($result.Exit -eq 0 -and -not $after.HasDevelopment)) {
        throw 'The verified development package could not be confirmed after the run.'
    }
    $result
}

Export-ModuleMember -Function Get-VoiceEmulatorIdentity, Get-VoiceApkPackage, Invoke-VerifiedVoiceAndroidOperation
