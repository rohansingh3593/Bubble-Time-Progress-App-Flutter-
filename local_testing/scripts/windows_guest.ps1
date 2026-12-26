$ErrorActionPreference = 'Stop'
$map = 'C:\MomentumQaData'
$session = (Get-Content -LiteralPath 'C:\MomentumQaBootstrap\session.txt' -Raw).Trim()
if ($session -notmatch '^\d{8}-\d{6}-\d{3}$' -or
    (Get-Content -LiteralPath "$map\sandbox.active" -Raw).Trim() -ne $session) {
    throw 'The Windows Sandbox session did not prove QA data ownership.'
}
$evidence = "$map\windows-$session"
$exitCode = 1
$visibility = 'Unavailable'
$fatal = ''
$app = $null
try {
    Set-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -Name Personal -Value $map
    # Set and verify the same Windows known folder used by path_provider.
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class MomentumQaDocuments {
    [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
    public static extern int SHSetKnownFolderPath(ref Guid id, uint flags, IntPtr token, string path);
    [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
    public static extern int SHGetKnownFolderPath(ref Guid id, uint flags, IntPtr token, out IntPtr path);
}
"@
    $documents = [Guid]'FDD39AD0-238F-46AF-ADB4-6C85480369C7'
    $zero = [IntPtr]::Zero
    if ([MomentumQaDocuments]::SHSetKnownFolderPath([ref]$documents, 0, $zero, $map) -ne 0) {
        throw 'Could not redirect the Windows Documents known folder in the guest.'
    }
    $buffer = [IntPtr]::Zero
    if ([MomentumQaDocuments]::SHGetKnownFolderPath([ref]$documents, 0, $zero, [ref]$buffer) -ne 0) {
        throw 'Could not read back the Windows Documents known folder.'
    }
    try { $actual = [Runtime.InteropServices.Marshal]::PtrToStringUni($buffer) }
    finally { [Runtime.InteropServices.Marshal]::FreeCoTaskMem($buffer) }
    if ($actual.TrimEnd('\') -ne $map -or -not (Test-Path -LiteralPath "$map\tasksbox.hive" -PathType Leaf)) {
        throw 'The guest Documents path or seeded Hive box is wrong.'
    }
    $startup = @{
        FilePath='C:\MomentumQaBinary\momentum.exe'; WorkingDirectory='C:\MomentumQaBinary'
        PassThru=$true; WindowStyle='Normal'
        RedirectStandardOutput="$evidence.stdout.log"; RedirectStandardError="$evidence.stderr.log"
    }
    $app = Start-Process @startup
    Start-Sleep -Seconds 6
    if ($app.HasExited) { throw "Momentum exited during startup with code $($app.ExitCode)." }
    try {
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
        $app.Refresh()
        $ui = [Windows.Automation.AutomationElement]::FromHandle($app.MainWindowHandle)
        $nodes = $ui.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition)
        $names = @($nodes | ForEach-Object { $_.Current.Name } | Where-Object { $_ })
        $names | Set-Content -LiteralPath "$evidence.ui.txt" -Encoding UTF8
        $openingStorage = $names -match 'Opening local data'
        if ($names -match 'could not open or back up your database' -or
            (-not $openingStorage -and $names -match 'Momentum storage')) {
            $visibility = 'Storage error shown'
        } elseif ($openingStorage) {
            $visibility = 'Storage was still opening when UI evidence was captured'
        } elseif ($names -match 'Ship the Python API pagination endpoint|Review pending GitHub pull requests|Prepare for the technical interview') {
            $visibility = 'A seeded task was visible in Windows UI Automation'
        } else {
            $visibility = 'Window open; verify fixture titles on Tasks'
        }
        $rect = [Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bitmap = [Drawing.Bitmap]::new($rect.Width, $rect.Height)
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        try {
            $graphics.CopyFromScreen($rect.Location, [Drawing.Point]::Empty, $rect.Size)
            $bitmap.Save("$evidence.png", [Drawing.Imaging.ImageFormat]::Png)
        } finally { $graphics.Dispose(); $bitmap.Dispose() }
    } catch {
        $visibility = "UI evidence unavailable: $($_.Exception.Message)"
    }
    $app.WaitForExit()
    $exitCode = $app.ExitCode
    if ($visibility -eq 'Storage error shown') { $exitCode = 1 }
} catch {
    $fatal = $_.Exception.Message
} finally {
    if ($null -ne $app -and -not $app.HasExited) { $app.WaitForExit() }
    $pending = "$evidence.exit.pending"
    @{exitCode=$exitCode; visibility=$visibility; error=$fatal; session=$session} |
        ConvertTo-Json | Set-Content -LiteralPath $pending -Encoding UTF8
    Remove-Item -LiteralPath "$map\sandbox.active"
    [IO.File]::Move($pending, "$evidence.exit.json")
}
