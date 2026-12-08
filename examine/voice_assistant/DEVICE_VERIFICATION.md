# Physical Android verification on Windows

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

## Prepare and run

```powershell
python tool/prepare_voice_model.py
flutter pub get
flutter analyze
flutter test
flutter test --dart-define=RUN_NATIVE_VOICE_TEST=true test/offline_voice_native_test.dart
flutter test integration_test/voice_assistant/voice_assistant_integration_test.dart -d $phone --flavor safe
flutter test integration_test/voice_assistant/voice_assistant_lifecycle_test.dart -d $phone --flavor safe
flutter test integration_test/voice_assistant/voice_assistant_device_test.dart -d $phone --flavor safe
```

The integration commands automatically install a debug test build under the same package ID as the app. Authorize deployment to a dedicated phone before executing them. The test harness uses a temporary Hive directory separate from existing tasks. When the first Android permission prompt appears, select **While using the app**. Flutter integration has no permission-dialog driver. For the live suite, follow each `VA_OPERATOR` instruction. Read the synthetic phrase once during its 8-second window and leave the phone alone while the test transcribes and saves. Stay quiet for the timeout case. If an attempt fails, record the case ID and last completed attempt. Correct the environment or file a defect before retesting, and keep both results.

To run builds, suites and reports with one command, use the runner below. Keep a second terminal open for app logs if test output is buffered.

```powershell
.\script\run_voice_assistant_tests.ps1 -DeviceId $phone -LiveSpeech -InstallApks
adb -s $phone logcat -v threadtime 'flutter:V' 'AndroidRuntime:E' 'AudioRecord:W' '*:S'
```

## Standalone debug and release

Run these only after authorizing the selected install. Stop after the debug install and complete its checklist before installing release. Build variants share the same package ID, so installing the next APK can replace the previous app. Preserve test data only when testing an upgrade. Use a dedicated device for a fresh install and confirm before removing existing app data.

```powershell
flutter build apk --flavor safe --debug
flutter build apk --flavor safe --release
$debugApk = 'build/app/outputs/flutter-apk/app-safe-debug.apk'
$releaseApk = 'build/app/outputs/flutter-apk/app-safe-release.apk'
Get-FileHash -Algorithm SHA256 $debugApk, $releaseApk

adb -s $phone install -r $debugApk
adb -s $phone shell dumpsys package com.example.momentum |
  Select-String 'RECORD_AUDIO|versionName|versionCode'
# Launch Momentum and complete the debug checklist before proceeding.
adb -s $phone install -r $releaseApk
adb -s $phone shell dumpsys package com.example.momentum |
  Select-String 'RECORD_AUDIO|versionName|versionCode'
# Launch Momentum and repeat the checks on the release APK.
```

For an upgrade, install an older APK built with the same application ID and signing key, save a synthetic task, and update to a higher version code with `install -r`. Confirm task data and permissions, then record again. The release artifact in this project is a debug-signed QA build. Test a separately signed distribution artifact before production sign-off.

## Manual checklist for each APK

- **Cold start and permission.** Launch Momentum. Open **Add Task → Add by voice**. Verify first request, grant, listen, speak *Add blue notebook for ten minutes*, and stop. Check the transcript and draft. Confirm exactly one saved task and its duration. Deny, repeat denial until prompt suppression if supported, revoke in Settings, then restore permission. Verify typed input remains usable throughout.
- **Edit and scope.** Open the saved task and tap **Update by voice**. Say *Rename this task to Weekly review*. Verify that the title changes only when the existing form is saved. Check the original due date and metadata. Try an unsupported command and verify the list remains unchanged. Test completion and ambiguous selection through **Offline voice tasks**.
- **Microphone privacy and speech quality.** With Android 12+ Mic access off, verify there is no actionable result, then re-enable it and repeat. Test silence, short/long commands, controlled background sound, unclear audio, Hindi, English and Auto. Record whether the meter responds before the final transcript. For a no-speech or wrong draft, cancel and record actual behavior.
- **Connectivity.** Compare stable, throttled and offline conditions. Disconnect WAN during a recording using the router or another device so the app stays in front. Reconnect and repeat. Optional backend error tests require an authorized staging build with cloud sync enabled.
- **Lifecycle and resources.** Press Home, lock the screen, and trigger an incoming call or controlled audio interruption on separate trials. Verify the microphone is released, no cancelled command is saved, and a new session works after returning. Force-stop and reopen the app to verify persistence. Compare memory and native logs before and after the 20-command run.
- **Upgrade and failure builds.** Use the dedicated-phone procedure for fresh install and upgrade. Build the intentional missing-model variant only in an isolated project copy. Confirm recovery by returning to the verified complete APK.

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
