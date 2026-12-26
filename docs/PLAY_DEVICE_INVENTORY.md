# Read-only Android inventory

Use Windows PowerShell in the repository root on your own trusted PC. Connect an authorized phone only when you choose to inspect it. Install current Android SDK platform-tools, put `adb` on PATH and run the following locally. Keep the output private.

```powershell
.\script\Inspect-Momentum.ps1 | Format-List
```

If multiple devices are attached, supply `-Serial` with the exact local value from `adb devices`. The script pins one authorized ADB transport, enumerates visible Android profiles without switching them and matches the exact legacy base ID `com.example.momentum` plus known isolated variants. Run separately with `-PackageId` for another verified base ID. A numeric profile ID distinguishes copies. Inspect each copy independently. A blank or unknown installer does not prove an installation came from any particular channel.

For signing verification, put the installed Android SDK build-tools version containing `aapt` and `apksigner` on PATH and configure Java. Only run this command if you approve a temporary local copy of the installed base APK for each matching copy.

```powershell
.\script\Inspect-Momentum.ps1 -ReadApkCertificate | Format-List
```

The script reads the installed package path, checks the copied APK's package and code, verifies its signature, and removes each temporary file on exit. It never reads private app storage or launches the app. If a profile or APK is inaccessible, a signer is ambiguous, or Android reports unexpected metadata, stop and leave that identity unverified. Do not change profiles or relax device protections to force access.

Compare the exact ID, version code and signer SHA-256 with a trusted distributed APK and any Play app-signing certificate. Record the highest distributed code independently. An upload key or installer name alone cannot confirm upgrade compatibility. This inventory cannot establish a working export or complete restore. Keep every installed copy intact until a migration has been independently verified.

Run `.\test\inspect_momentum_test.ps1` to exercise synthetic fixtures with no device.
