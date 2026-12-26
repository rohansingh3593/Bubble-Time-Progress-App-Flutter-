$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class MomentumSmokeWindow {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string title);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    public static bool Exists(int expectedProcess) {
        IntPtr window = IntPtr.Zero;
        do {
            window = FindWindowEx(IntPtr.Zero, window, "FLUTTER_RUNNER_WIN32_WINDOW", null);
            uint processId;
            if (window != IntPtr.Zero && GetWindowThreadProcessId(window, out processId) != 0 && processId == expectedProcess) {
                return true;
            }
        } while (window != IntPtr.Zero);
        return false;
    }
}
'@
$exe = (Resolve-Path -LiteralPath 'build/windows/x64/runner/Release/momentum.exe').Path
$clock = [Diagnostics.Stopwatch]::StartNew()
$process = Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru -WindowStyle Hidden
try {
    if (!$process.WaitForInputIdle(15000)) { throw 'Momentum did not activate the Windows message loop.' }
    do {
        $process.Refresh()
        if ($process.HasExited) { throw "Momentum exited with $($process.ExitCode)." }
        if ([MomentumSmokeWindow]::Exists($process.Id) -and $process.Responding) {
            "Momentum opened a responsive Windows window in $($clock.ElapsedMilliseconds) ms with a working set of $($process.WorkingSet64) bytes."
            return
        }
        Start-Sleep -Milliseconds 200
    } while ($clock.Elapsed.TotalSeconds -lt 20)
    throw 'Momentum did not show a responsive window.'
} finally {
    if (!$process.HasExited) { Stop-Process -Id $process.Id -Force }
}
