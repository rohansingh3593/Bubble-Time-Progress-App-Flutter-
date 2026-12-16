param([switch]$Rebuild)
. "$PSScriptRoot/common.ps1"

Use-QaLock {
    $sandbox = Join-Path $env:SystemRoot 'System32/WindowsSandbox.exe'
    if (-not (Test-Path -LiteralPath $sandbox -PathType Leaf)) {
        $edition = (Get-ItemProperty 'HKLM:/SOFTWARE/Microsoft/Windows NT/CurrentVersion').EditionID
        throw "Windows Sandbox is unavailable on this host ($edition). No desktop instance was launched."
    }
    Assert-WindowsClosed
    Initialize-QaTools
    Assert-Clone
    $baseline = Get-VerifiedBaseline
    $runner = Join-Path $Clone 'build/windows/x64/runner/Debug'
    $exe = Join-Path $runner $Config.windows.runner
    $build = Join-Path $Root 'workspace/windows-build.json'
    foreach ($path in @($runner,$exe,$build)) { Assert-QaPath $path }
    if ($Rebuild -or -not (Test-Path -LiteralPath $exe) -or -not (Test-Path -LiteralPath $build)) {
        Invoke-Flutter (@('build','windows','--debug','--no-pub') + $Defines) "windows-build-$(Get-Stamp).log"
        @{commit=$Config.commit; sha256=(Get-FileHash -LiteralPath $exe).Hash} |
            ConvertTo-Json | Set-Content -LiteralPath $build -Encoding UTF8
    }
    $meta = Get-Content -LiteralPath $build -Raw | ConvertFrom-Json
    if ($meta.commit -ne $Config.commit -or $meta.sha256 -ne (Get-FileHash -LiteralPath $exe).Hash) {
        throw 'The Windows build provenance or checksum differs. Run with -Rebuild.'
    }
    Set-WindowsDb $baseline
    $session = Get-Stamp
    $active = Join-Path $WinState 'sandbox.active'
    $result = Join-Path $WinState "windows-$session.exit.json"
    $bootstrap = Join-Path $Root 'workspace/windows-bootstrap'
    Assert-QaPath $bootstrap
    New-Item -ItemType Directory -Path $bootstrap -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'windows_guest.ps1') -Destination $bootstrap -Force
    Set-Content -LiteralPath (Join-Path $bootstrap 'session.txt') -Value $session -Encoding ASCII
    $configFile = Join-Path $Root "workspace/windows-$session.wsb"
    $exeMap = [Security.SecurityElement]::Escape($runner)
    $bootstrapMap = [Security.SecurityElement]::Escape($bootstrap)
    $stateMap = [Security.SecurityElement]::Escape($WinState)
    @"
<Configuration>
  <Networking>Disable</Networking>
  <ClipboardRedirection>Disable</ClipboardRedirection>
  <PrinterRedirection>Disable</PrinterRedirection>
  <MappedFolders>
    <MappedFolder><HostFolder>$exeMap</HostFolder><SandboxFolder>C:\MomentumQaBinary</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>
    <MappedFolder><HostFolder>$bootstrapMap</HostFolder><SandboxFolder>C:\MomentumQaBootstrap</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>
    <MappedFolder><HostFolder>$stateMap</HostFolder><SandboxFolder>C:\MomentumQaData</SandboxFolder><ReadOnly>false</ReadOnly></MappedFolder>
  </MappedFolders>
  <LogonCommand><Command>powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\MomentumQaBootstrap\windows_guest.ps1</Command></LogonCommand>
</Configuration>
"@ | Set-Content -LiteralPath $configFile -Encoding UTF8
    Set-Content -LiteralPath $active -Encoding ASCII -Value $session
    $startup = @{
        FilePath=$sandbox; ArgumentList=('"' + $configFile + '"'); PassThru=$true
        WindowStyle='Normal'
    }
    try { Start-Process @startup | Out-Null }
    catch { Remove-Item -LiteralPath $active; throw }
    Write-Host 'Close Momentum inside Windows Sandbox to finish. The QA database persists across sessions.'
    while (-not (Test-Path -LiteralPath $result)) { Start-Sleep -Seconds 3 }
    foreach ($entry in @(
        @{Name="windows-$session.stdout.log"; Folder='logs'},
        @{Name="windows-$session.stderr.log"; Folder='logs'},
        @{Name="windows-$session.png"; Folder='screenshots'},
        @{Name="windows-$session.ui.txt"; Folder='reports'},
        @{Name="windows-$session.exit.json"; Folder='reports'}
    )) {
        $saved = Join-Path $WinState $entry.Name
        if (Test-Path -LiteralPath $saved) {
            Copy-Item -LiteralPath $saved -Destination (Join-Path $Root $entry.Folder)
        }
    }
    $status = Get-Content -LiteralPath $result -Raw | ConvertFrom-Json
    if ($status.exitCode -ne 0) { throw "Windows guest reported an error. See $result." }
}
