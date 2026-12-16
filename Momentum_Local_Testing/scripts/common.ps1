Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (Test-Path Variable:PSNativeCommandUseErrorActionPreference) {
    $PSNativeCommandUseErrorActionPreference = $false
}
$script:Root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$script:Config = Get-Content -LiteralPath (Join-Path $Root 'config/local_test_config.json') -Raw | ConvertFrom-Json
if (-not [IO.Path]::IsPathRooted($Config.original_repo)) {
    $Config.original_repo = [IO.Path]::GetFullPath((Join-Path $Root $Config.original_repo))
}
$script:AppRoot = $Config.original_repo
$script:ArtifactRoot = Join-Path (Split-Path -Parent $Root) 'artifacts'
$script:FixtureRoot = Join-Path $ArtifactRoot 'test_data'
$script:StorageRoot = Join-Path $ArtifactRoot 'storage'
$script:Baseline = Join-Path $ArtifactRoot 'baseline'
$script:LegacyBaseline = Join-Path $Root 'storage/baseline'
$script:BackupRoot = Join-Path $ArtifactRoot 'backups'
$script:WinState = Join-Path $StorageRoot 'windows'
$script:AndroidState = Join-Path $StorageRoot 'android'
$script:HiveName = 'tasksbox.hive'
$script:Defines = @('--dart-define=MOMENTUM_CLOUD_SYNC_ENABLED=false',
    '--dart-define=MOMENTUM_API_BASE_URL=http://127.0.0.1:9',
    '--dart-define=MOMENTUM_WS_URL=ws://127.0.0.1:9')

function Assert-QaPath([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    $original = [IO.Path]::GetFullPath($Config.original_repo).TrimEnd('\')
    $inRepoQa = Join-Path $original 'Momentum_Local_Testing'
    $isInRepoQa = $Root.Equals($inRepoQa, 'OrdinalIgnoreCase')
    $inQaFolder = $full.Equals($Root, 'OrdinalIgnoreCase') -or $full.StartsWith($Root + '\', 'OrdinalIgnoreCase')
    $inArtifacts = $isInRepoQa -and ($full.Equals($ArtifactRoot, 'OrdinalIgnoreCase') -or
        $full.StartsWith($ArtifactRoot + '\', 'OrdinalIgnoreCase'))
    if ($Root.Equals($original, 'OrdinalIgnoreCase') -or
        ($Root.StartsWith($original + '\', 'OrdinalIgnoreCase') -and -not $isInRepoQa) -or
        -not ($inQaFolder -or $inArtifacts)) {
        throw "Path is outside the QA workspace and artifact folder: $Path"
    }
    $itemPath = $full
    while ($itemPath) {
        if (Test-Path -LiteralPath $itemPath) {
            if ((Get-Item -LiteralPath $itemPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Refusing a linked or redirected path: $itemPath"
            }
        }
        $itemPath = Split-Path -LiteralPath $itemPath
    }
}

function Get-Stamp { Get-Date -Format 'yyyyMMdd-HHmmss-fff' }

function Use-QaLock([scriptblock]$Work) {
    $path = Join-Path $Root 'workspace/qa.operation.lock'
    Assert-QaPath $path
    New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
    try {
        $lock = [IO.File]::Open($path, 'OpenOrCreate', 'ReadWrite', 'None')
    } catch {
        throw 'Another QA script is running. Wait for it to finish.'
    }
    try { & $Work } finally { $lock.Dispose() }
}

function Invoke-Checked([string]$File, [string[]]$Arguments) {
    $prior = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $File @Arguments 2>&1 | ForEach-Object {
            if ($_ -is [Management.Automation.ErrorRecord]) { Write-Host $_.ToString() }
            else { $_ }
        }
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prior }
    if ($code -ne 0) { throw "$File exited with code $code." }
}

function Invoke-Logged([string]$File, [string[]]$Arguments, [string]$Log) {
    Assert-QaPath $Log
    $prior = $ErrorActionPreference
    try {
        # Windows PowerShell can represent redirected native stderr as error records.
        $ErrorActionPreference = 'Continue'
        & $File @Arguments 2>&1 | ForEach-Object { $_.ToString() } | Tee-Object -FilePath $Log
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prior }
    if ($code -ne 0) { throw "$File exited with code $code. See $Log" }
}

function Assert-AppCheckout {
    $top = Invoke-Checked git @('-C', $AppRoot, 'rev-parse', '--show-toplevel')
    if ([IO.Path]::GetFullPath($top) -ne $AppRoot -or (Split-Path -Parent $Root) -ne $AppRoot -or
        -not (Test-Path -LiteralPath (Join-Path $AppRoot 'pubspec.yaml') -PathType Leaf)) {
        throw 'Run the QA scripts from Momentum_Local_Testing inside the Momentum app checkout.'
    }
}

function Initialize-QaTools {
    $dirs = @('logs', 'reports', 'screenshots', 'workspace/temp', 'workspace/gradle') |
        ForEach-Object { Join-Path $Root $_ }
    foreach ($path in $dirs + @($BackupRoot, $WinState, (Join-Path $AndroidState 'android-user'))) {
        Assert-QaPath $path
        New-Item -ItemType Directory -Path $path -Force | Out-Null
    }
    $env:TEMP = $env:TMP = Join-Path $Root 'workspace/temp'
    $env:CI = 'true'
    $env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
    $env:DART_SUPPRESS_ANALYTICS = 'true'
    $env:GRADLE_USER_HOME = Join-Path $Root 'workspace/gradle'
    $env:ANDROID_USER_HOME = Join-Path $AndroidState 'android-user'
    $env:ANDROID_EMULATOR_HOME = $env:ANDROID_USER_HOME
    $env:ANDROID_AVD_HOME = Join-Path $AndroidState 'avd'
    foreach ($name in @('MOMENTUM_ANDROID_DEBUG_KEYSTORE','MOMENTUM_KEYSTORE_PATH',
            'MOMENTUM_KEYSTORE_PASSWORD','MOMENTUM_KEY_ALIAS','MOMENTUM_KEY_PASSWORD',
            'MOMENTUM_KEYSTORE_TYPE','MOMENTUM_MAGIC_ANDROID_LIBS')) {
        Remove-Item "Env:$name" -ErrorAction SilentlyContinue
    }
    $null = Get-Command flutter, git, python
}

function Invoke-Flutter([string[]]$Arguments, [string]$LogName) {
    $generated = @('linux/flutter/generated_plugin_registrant.cc',
        'linux/flutter/generated_plugin_registrant.h','linux/flutter/generated_plugins.cmake',
        'macos/Flutter/GeneratedPluginRegistrant.swift','windows/flutter/generated_plugin_registrant.cc',
        'windows/flutter/generated_plugin_registrant.h','windows/flutter/generated_plugins.cmake')
    $original = @{}
    foreach ($name in $generated) {
        $path = Join-Path $AppRoot $name
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $original[$path] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($path))
        } else { $original[$path] = $null }
    }
    $log = Join-Path $Root "logs/$LogName"
    Push-Location -LiteralPath $AppRoot
    try { Invoke-Logged flutter (@('--no-version-check') + $Arguments) $log }
    finally {
        Pop-Location
        foreach ($path in $original.Keys) {
            $exists = Test-Path -LiteralPath $path -PathType Leaf
            if ($null -eq $original[$path]) {
                if ($exists) { Remove-Item -LiteralPath $path }
            } elseif (-not $exists -or [Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) -cne $original[$path]) {
                [IO.File]::WriteAllBytes($path, [Convert]::FromBase64String($original[$path]))
            }
        }
    }
}

function Get-AppSourceId {
    $paths = @('lib','assets','native','android','web','windows','pubspec.yaml','pubspec.lock')
    $head = Invoke-Checked git @('-C',$AppRoot,'rev-parse','HEAD')
    $changes = Invoke-Checked git (@('-C',$AppRoot,'diff','--binary','--no-ext-diff','HEAD','--') + $paths)
    $newFiles = Invoke-Checked git (@('-C',$AppRoot,'-c','core.quotePath=false','ls-files','--others','--exclude-standard','--') + $paths)
    $newHashes = foreach ($name in $newFiles) {
        if ($name) { "$name $((Get-FileHash -LiteralPath (Join-Path $AppRoot $name)).Hash)" }
    }
    $parts = @($head) + @($changes) + @($newHashes) + $Defines
    return ($parts | git -C $AppRoot hash-object --stdin)
}

function Test-QaBuild([string]$File, [string]$Proof, [string]$SourceId) {
    if (-not (Test-Path -LiteralPath $File -PathType Leaf) -or -not (Test-Path -LiteralPath $Proof -PathType Leaf)) {
        return $false
    }
    $meta = Get-Content -LiteralPath $Proof -Raw | ConvertFrom-Json
    return ($meta.PSObject.Properties['sourceId'] -and $meta.sourceId -eq $SourceId -and
        $meta.sha256 -eq (Get-FileHash -LiteralPath $File).Hash)
}

function Save-QaBuildProof([string]$File, [string]$Proof, [string]$SourceId) {
    @{sourceId=$SourceId; sha256=(Get-FileHash -LiteralPath $File).Hash} |
        ConvertTo-Json | Set-Content -LiteralPath $Proof -Encoding UTF8
}

function Get-BaselineFolder {
    Assert-QaPath $Baseline
    if (Test-Path -LiteralPath $Baseline) { return $Baseline }
    Assert-QaPath $LegacyBaseline
    if (Test-Path -LiteralPath $LegacyBaseline) { return $LegacyBaseline }
    return $Baseline
}

function Get-VerifiedBaseline {
    $folder = Get-BaselineFolder
    $db = Join-Path $folder $HiveName
    $marker = Join-Path $folder 'baseline.json'
    Assert-QaPath $db
    Assert-QaPath $marker
    if (-not (Test-Path -LiteralPath $db) -or -not (Test-Path -LiteralPath $marker)) {
        throw 'The verified Hive baseline is missing. Run seed_test_data.ps1.'
    }
    $meta = Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json
    if ($meta.commit -ne $Config.commit -or (Get-FileHash -LiteralPath $db).Hash -ne $meta.databaseSha256) {
        throw 'The baseline failed its commit or checksum check.'
    }
    return $db
}

function Save-RuntimeBackup([string]$Platform, [string]$Source) {
    Assert-QaPath $Source
    $target = Join-Path $BackupRoot "$Platform-$(Get-Stamp)"
    Assert-QaPath $target
    New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null
    New-Item -ItemType Directory -Path $target | Out-Null
    $destination = Join-Path $target $HiveName
    Copy-Item -LiteralPath $Source -Destination $destination
    @{
        platform = $Platform
        commit = $Config.commit
        databaseSha256 = (Get-FileHash -LiteralPath $destination).Hash
        createdAt = (Get-Date).ToString('o')
    } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $target 'backup.json') -Encoding UTF8
    return $target
}

function Get-VerifiedBackup([string]$Platform, [string]$Name) {
    if ($Name -notmatch ('^' + $Platform + '-\d{8}-\d{6}-\d{3}$')) {
        throw "Expected an exact backup folder name for $Platform."
    }
    $backup = Join-Path $BackupRoot $Name
    Assert-QaPath $backup
    if (-not (Test-Path -LiteralPath $backup)) { $backup = Join-Path $Root "backups/$Name" }
    $db = Join-Path $backup $HiveName
    $marker = Join-Path $backup 'backup.json'
    Assert-QaPath $db
    Assert-QaPath $marker
    $meta = Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json
    if ($meta.platform -ne $Platform -or $meta.commit -ne $Config.commit -or
        (Get-FileHash -LiteralPath $db).Hash -ne $meta.databaseSha256) {
        throw 'Backup identity or checksum does not match.'
    }
    return $db
}

function Assert-WindowsClosed {
    $active = Join-Path $WinState 'sandbox.active'
    Assert-QaPath $active
    if (Test-Path -LiteralPath $active) {
        throw 'Close the app inside Windows Sandbox and wait for its end marker before changing the runtime database.'
    }
}

function Set-WindowsDb([string]$Source, [switch]$Replace) {
    Assert-WindowsClosed
    $db = Join-Path $WinState $HiveName
    Assert-QaPath $db
    Assert-QaPath $Source
    if ((Test-Path -LiteralPath $db) -and -not $Replace) {
        Write-Host 'Windows QA database already exists and was preserved.'
        return
    }
    $pending = Join-Path $WinState ("db-" + [guid]::NewGuid().ToString('N') + '.pending')
    Copy-Item -LiteralPath $Source -Destination $pending
    if (Test-Path -LiteralPath $db) {
        $backup = Save-RuntimeBackup windows $db
        [IO.File]::Replace($pending, $db, (Join-Path $backup $HiveName))
    } else {
        [IO.File]::Move($pending, $db)
    }
}
