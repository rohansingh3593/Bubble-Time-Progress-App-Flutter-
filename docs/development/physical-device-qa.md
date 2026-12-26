# Momentum physical-device QA

Run these checks against the same commit as the automated suites. Use an authorized lab device, an isolated QA install, and disposable test data. For release approval, test the exact staged APK bytes. For upgrade qualification, install a verified distributed APK first and create the fixture there. Back up the fixture before replacing that build. See [historical upgrade and recovery](../operations/storage-upgrade-and-rollback.md#historical-apk-qualification).

## Devices and setup

| Device | Variations |
| --- | --- |
| Android physical QA phone | Supported arm64 device, preferably Samsung, with genuine on-device voice and Magic Todo inference, runtime permissions, and Android lifecycle cases |
| Minimum Android API emulator | Read the staged APK's `sdkVersion` using `aapt dump badging`. The local Phase 11 QA builds declare API 24. Include small screen, large system text, and navigation. |
| Recent Android API emulator | Recent supported Android API, current platform permission prompts, light and dark themes, and historical matrix scenarios |
| Constrained-memory Android emulator | Record configured RAM, free storage, fixture size, and profile or release timing. Exercise repeated entry points and verify data and process health after each run. |
| iPhone | Oldest iOS release supported by the build and a current iOS release, Dynamic Type, light and dark appearance |
| Android phone and laptop | Private Wi-Fi and phone hotspot with mobile data off, Local Web pairing and live edits, and reconnection |
| Windows desktop | Release executable on the supported Windows version, 100% and high-DPI scaling, offline startup, persistence, keyboard navigation, and backup recovery |
| Web browser | Release web bundle on the supported browser matrix, IndexedDB persistence, reload, offline behavior, keyboard navigation, and separate-profile recovery |

On Android, enable USB debugging, authorize the workstation, and check the target serial. Use the `safe` flavor on a QA device. On iOS, enable Developer Mode, pair the phone to an Xcode workstation, configure signing for the test target, and check the device ID.

```sh
flutter devices
adb devices -l
flutter test --no-pub -d <android-serial> --flavor safe integration_test/journey_persistence_test.dart
flutter test --no-pub -d <android-serial> --flavor safe integration_test/magic_todo_journey_test.dart
flutter test --no-pub -d <ios-device-id> integration_test/journey_persistence_test.dart
```

The journey test uses its own temporary Hive directory and exercises the app routes. Run the manual process-kill and OS lifecycle cases separately so they exercise the installed app and its real storage location.

On Windows, gather host and Android information with PowerShell from the repository root. Use the package identity for the exact build under test when reviewing Android output. Never capture logs from a device with real user records.

```powershell
flutter devices
adb devices -l
$sdkTools = Join-Path $env:ANDROID_HOME 'build-tools/36.0.0'
& "$sdkTools/aapt.exe" dump badging .\qa\momentum.apk | Select-String '^package:|^sdkVersion:'
Get-FileHash -Algorithm SHA256 .\qa\momentum.apk
flutter build windows --release
flutter build web --release --no-web-resources-cdn
```

On Linux, use `$ANDROID_HOME/build-tools/36.0.0/aapt` and `sha256sum` for Android identity checks. The Windows release build runs on a Windows runner. Serve `build/web` over HTTP or HTTPS using `python -m http.server 8080 --directory build/web --bind 127.0.0.1` for the local web smoke test and use a fresh browser profile. Record browser version, build checksum or manifest, and results for each environment. Review [CI checks](ci.md) and the [performance qualification procedure](../performance/phase08/README.md) for their exact settings and acceptance measurements.

## Manual procedures

| ID | Steps | Evidence of success |
| --- | --- | --- |
| DEVICE-01 Capture and recover | In Today, add a task with tomorrow’s date and a scheduled time. Find it in Plan. Complete it, reopen it, delete it, then tap Undo. Kill the app directly from OS controls, launch again, and revisit the day. | The task stays in tomorrow’s bucket with the same schedule. Completion changes once per tap and Undo restores one task. The restored task is available after launch. |
| DEVICE-02 Journey and reflection | In Journal, type a draft. Background the app, open it, and save the reflection. In More → Journey, add a milestone linked to a task. Delete and undo the milestone. Kill and restart the app, then revisit both views. | The draft survives backgrounding. The saved reflection, linked task, and restored milestone survive relaunch without duplicate entries. |
| DEVICE-03 Magic Todo | On a task, generate suggestions, edit and apply them, and complete a subtask. Start Focus, background and lock the phone, then return. Save and exit the session, kill the app, restart, and resume Focus before finishing. Repeat while offline. | The task retains its subtasks and completion state. Focus resumes the saved step and position. Offline behavior and errors follow the installed model configuration. |
| DEVICE-04 Microphone | Deny microphone permission, enter text manually, then enable permission in OS settings. Open voice capture, speak a short command, and submit the reviewed draft. Repeat with the app interrupted mid-recording by backgrounding or a call. | Manual capture works after denial. Granted permission enables capture. Interrupted recording releases the microphone and allows a fresh capture without duplicating a task. |
| DEVICE-05 Instructions and budget | At a large text size, open the actions for a standalone instruction in portrait and landscape. Select two options, save, and change the same occurrence to Missed. Fund a reward goal from an available balance using a value larger than the remaining target. | All instruction actions can be reached by scrolling. Revising the occurrence clears its previous bonus. Funding records one debit for the amount applied to the goal. |
| DEVICE-06 Offline Local Web | With mobile data and upstream internet off, pair a laptop over trusted Wi-Fi. Add a task from the laptop and complete it on the phone. Stop sharing, reopen the app, and pair again using the phone hotspot. Exercise the steps in [Local Web](../guides/local-web.md#verification). | Phone and browser show the same task and completion. Restart and reconnect keep the change. The closed session can no longer write. |
| DEVICE-07 Upgrade and rollback rehearsal | In the previous release populate tasks, a routine, a journal, a reward entry, and Magic Todo steps. Keep a backup. Install the candidate over the previous build with the same application ID and signing identity. Relaunch twice, compare the fixture, and exercise the documented recovery import in an isolated install. | IDs, due dates, selected settings, history, and subtask state are preserved. A second launch introduces no duplicates. Recovery restores the fixture and reports any rejected records. |
| DEVICE-08 Palette and accessibility | Select a different palette. Visit Today, Plan, Progress, More, and their detail routes. Scroll long content, open and close the keyboard, rotate where supported, and navigate back with the OS gesture. Repeat at large system text in light and dark appearance. | The selected wallpaper keeps its crop and viewport position. Today’s tint extends behind its app bar. Controls remain reachable and text stays readable with the keyboard open. |
| DEVICE-09 First launch and scale | Launch the release for the first time and again after a full process stop. Open a fixture with at least 1,500 historical tasks. Create and move a task, change its priority, verify its notes and subtasks, and inspect productivity and reward totals before and after restart. | Both launches reach the user interface. The moved task retains its ID and fields. Totals and history are stable across restart and match the calculated fixture expectations. |
| DEVICE-10 Native runtime | Load the approved on-device model on physical Android. Run a documented Magic Todo prompt and voice fixture, deny network access, run them again, and record model identity, ABI, timing and peak memory. Repeat after backgrounding and resuming. | Physical execution exercises the linked native delegate and local model. Reviewed suggestions and transcription are available offline where configured. Log model-load or inference failures by error category using synthetic inputs. |

Record the Git SHA, APK checksum or release build identity, version name and code, package, build mode, device model, OS and Android API, ABI, emulator RAM where applicable, screen orientation, display scaling, text size, network state, fixture version, and Pass/Fail/Blocked for each ID. Record the first failing step, expected and actual behavior, reproduction frequency, and sanitized evidence reference. Use separate results for physical hardware, emulators, Windows host, browser and mocked inference. Prior Phase 08 native emulator evidence and Phase 09 UI captures remain useful for regression comparisons. Phase 11 qualification requires candidate-bound runs on the listed targets.
