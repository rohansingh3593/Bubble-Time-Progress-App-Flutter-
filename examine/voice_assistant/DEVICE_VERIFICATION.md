# Android verification on Windows

## Automated verification on a disposable emulator

Create or select an Android Virtual Device with synthetic data, then identify its exact serial with `adb devices -l`. Run Android integration tests through the guarded runner. It verifies the emulator and the built APK's `com.example.momentum.dev` application ID, runs Flutter's integration driver against that exact APK with automatic teardown disabled, and records both package inventories. The release package `com.example.momentum` can coexist and its installed identity is checked after each run, including driver failures.

```powershell
python tool/prepare_voice_model.py
flutter pub get
flutter analyze
flutter test
flutter test --dart-define=RUN_NATIVE_VOICE_TEST=true test/offline_voice_native_test.dart
$emulator = 'emulator-5554'
.\script\run_voice_assistant_tests.ps1 -DeviceId $emulator -LiveSpeech -InstallApks
adb -s $emulator logcat -v threadtime 'flutter:V' 'AndroidRuntime:E' 'AudioRecord:W' '*:S'
```

Use `-LiveSpeech` with the emulator's host microphone enabled. When Android requests permission, select **While using the app**. Follow each `VA_OPERATOR` instruction during its 8-second window. Record failures with their case ID and last completed attempt.

## Connect and authorize the handset

1. Use a dedicated Android phone with synthetic tasks only. In Settings, open About phone and tap Build number seven times. Some manufacturers put Build number under Software information. Enter the device PIN if asked.
2. Open Developer options and enable **USB debugging**. Connect a data-capable cable and unlock the phone. Approve the computer's RSA prompt only if it is your development PC. Install the OEM USB driver in Windows if the phone remains absent.
3. In Android Studio's SDK Manager, install Android SDK Platform-Tools and Android SDK Command-line Tools (latest). Review SDK licenses before accepting them. Android Studio's embedded JDK or the project-compatible Java installation must be available to Gradle.
4. Check the serial and device state. An `unauthorized` row requires accepting the phone prompt. An `offline` row requires reconnecting or restarting ADB. A blank list often means the cable, USB mode, USB driver or developer settings need attention. Choose the handset, verify its model, and leave it unlocked for testing.

If `flutter doctor -v` shows Android Studio's Java 25 runtime, configure Flutter to use a JDK 17 or 21 for this repository's Gradle 8.14 wrapper. `flutter config --jdk-dir='<PATH_TO_JDK_21>'` changes Flutter's user-wide Java setting. Review the existing setting before changing it.

```powershell
flutter doctor -v
flutter doctor --android-licenses
adb version
adb devices -l
flutter devices
$phone = '<AUTHORIZED_PHYSICAL_ANDROID_SERIAL>'
adb -s $phone shell getprop ro.product.model
adb -s $phone shell getprop ro.build.version.sdk
adb -s $phone shell getprop ro.product.cpu.abilist
```

[Android USB setup](https://developer.android.com/studio/run/device.html) · [ADB reference](https://developer.android.com/tools/adb)

## Standalone debug and release

Use the guarded runner's `-InstallApks` switch for standalone development installation. Build the release APK separately using the configured release signing variables. Perform upgrade and downgrade tests on a disposable emulator with synthetic data and APKs signed by a disposable test key.

```powershell
flutter build apk --flavor safe --debug
flutter build apk --flavor safe --release
$releaseApk = 'build/app/outputs/flutter-apk/app-safe-release.apk'
Get-FileHash -Algorithm SHA256 $releaseApk
adb -s $emulator shell dumpsys package com.example.momentum.dev |
  Select-String 'RECORD_AUDIO|versionName|versionCode'
```

On the disposable emulator, verify both APKs have the same application ID and test certificate, install the older APK, and save a synthetic task. Update to a higher version code and confirm task data and permissions. Use the `pro.ps1` release reference checks and the repository's data recovery procedure when validating a distribution rollback.

## Manual checklist for each APK

- **Cold start and permission.** Launch Momentum. Open **Add Task → Add by voice**. Verify first request, grant, listen, speak *Add blue notebook for ten minutes*, and stop. Check the transcript and draft. Confirm exactly one saved task and its duration. Deny, repeat denial until prompt suppression if supported, revoke in Settings, then restore permission. Verify typed input remains usable throughout.
- **Edit and scope.** Open the saved task and tap **Update by voice**. Say *Rename this task to Weekly review*. Verify that the title changes only when the existing form is saved. Check the original due date and metadata. Try an unsupported command and verify the list remains unchanged. Test completion and ambiguous selection through **Offline voice tasks**.
- **Microphone privacy and speech quality.** With Android 12+ Mic access off, verify there is no actionable result, then re-enable it and repeat. Test silence, short/long commands, controlled background sound, unclear audio, Hindi, English and Auto. Record whether the meter responds before the final transcript. For a no-speech or wrong draft, cancel and record actual behavior.
- **Connectivity.** Compare stable, throttled and offline conditions. Disconnect WAN during a recording using the router or another device so the app stays in front. Reconnect and repeat. Optional backend error tests require an authorized staging build with cloud sync enabled.
- **Lifecycle and resources.** Press Home, lock the screen, and trigger an incoming call or controlled audio interruption on separate trials. Verify the microphone is released, no cancelled command is saved, and a new session works after returning. Force-stop and reopen the app to verify persistence. Compare memory and native logs before and after the 20-command run.
- **Upgrade and failure builds.** Exercise fresh installs and upgrades on a disposable emulator. Build the intentional missing-model variant in an isolated project copy. Confirm recovery by returning to the verified complete APK.

## Capture evidence

Store local artifacts under the ignored runs directory. Record case ID, device model/API, APK digest, local timestamps, expected/actual form values, status and a sanitized diagnostic. Do not attach raw speech, personal tasks, unrestricted device logs, account data or secrets.

```powershell
$runRoot = 'examine/voice_assistant/runs/manual-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
New-Item -ItemType Directory -Path $runRoot -Force | Out-Null
adb -s $phone logcat -d -t 1200 -v threadtime 'flutter:V' 'AndroidRuntime:E' 'AudioRecord:W' '*:S' |
  Set-Content (Join-Path $runRoot 'android-logcat.log') -Encoding utf8
flutter logs -d $phone | Tee-Object -FilePath (Join-Path $runRoot 'flutter-app.log')
# Stop live collection with Ctrl+C. Run the following at idle before and after stress.
adb -s $phone shell dumpsys meminfo com.example.momentum |
  Set-Content (Join-Path $runRoot 'memory-after.txt') -Encoding utf8
adb -s $phone shell screencap -p /sdcard/va-test-screen.png
adb -s $phone pull /sdcard/va-test-screen.png (Join-Path $runRoot 'VA_RELEASE_004.png')
```

On a clean screen, `adb -s $phone shell screenrecord --time-limit 30 /sdcard/va-test-screen.mp4` captures a short video. Pull it with ADB into the private run folder. Clear the captured files from the test phone after reviewing them. Screenshots and recordings are optional and should contain synthetic data only.

Use these execution statuses in the case CSV. **PASS** requires the expected result and evidence. **FAIL** records a mismatch. **BLOCKED** records the external prerequisite. **MANUAL VERIFICATION REQUIRED** means human interaction is needed. **NOT EXECUTED** means the case was not run.
