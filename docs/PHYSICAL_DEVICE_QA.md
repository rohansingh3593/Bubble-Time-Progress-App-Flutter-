# Momentum physical-device QA

Run these checks against the same commit as the automated suites. Use an isolated QA install and disposable test data. For an upgrade rehearsal, install the previous release build first and create the fixture there. Back up the fixture before replacing that build.

## Devices and setup

| Device | Variations |
| --- | --- |
| Android phone | Oldest Android release supported by the build, small screen, large system text, gesture navigation |
| Android phone | Current Android release, arm64, latest platform permission prompts, light and dark themes |
| iPhone | Oldest iOS release supported by the build and a current iOS release, Dynamic Type, light and dark appearance |
| Two phones with QA sync accounts | Wi-Fi, airplane mode, reconnection, simultaneous edits |

On Android, enable USB debugging, authorize the workstation, and check the target serial. Use the `safe` flavor on a QA device. On iOS, enable Developer Mode, pair the phone to an Xcode workstation, configure signing for the test target, and check the device ID.

```sh
flutter devices
adb devices -l
flutter test --no-pub -d <android-serial> --flavor safe integration_test/journey_persistence_test.dart
flutter test --no-pub -d <android-serial> --flavor safe integration_test/magic_todo_journey_test.dart
flutter test --no-pub -d <ios-device-id> integration_test/journey_persistence_test.dart
```

The journey test uses its own temporary Hive directory and exercises the app routes. Run the manual process-kill and OS lifecycle cases separately so they exercise the installed app and its real storage location.

## Manual procedures

| ID | Steps | Evidence of success |
| --- | --- | --- |
| DEVICE-01 Capture and recover | In Today, add a task with tomorrow’s date and a scheduled time. Find it in Plan. Complete it, reopen it, delete it, then tap Undo. Kill the app directly from OS controls, launch again, and revisit the day. | The task stays in tomorrow’s bucket with the same schedule. Completion changes once per tap and Undo restores one task. The restored task is available after launch. |
| DEVICE-02 Journey and reflection | In Journal, type a draft. Background the app, open it, and save the reflection. In More → Journey, add a milestone linked to a task. Delete and undo the milestone. Kill and restart the app, then revisit both views. | The draft survives backgrounding. The saved reflection, linked task, and restored milestone survive relaunch without duplicate entries. |
| DEVICE-03 Magic Todo | On a task, generate suggestions, edit and apply them, and complete a subtask. Start Focus, background and lock the phone, then return. Save and exit the session, kill the app, restart, and resume Focus before finishing. Repeat while offline. | The task retains its subtasks and completion state. Focus resumes the saved step and position. Offline behavior and errors follow the installed model configuration. |
| DEVICE-04 Microphone | Deny microphone permission, enter text manually, then enable permission in OS settings. Open voice capture, speak a short command, and submit the reviewed draft. Repeat with the app interrupted mid-recording by backgrounding or a call. | Manual capture works after denial. Granted permission enables capture. Interrupted recording releases the microphone and allows a fresh capture without duplicating a task. |
| DEVICE-05 Instructions and budget | At a large text size, open the actions for a standalone instruction in portrait and landscape. Select two options, save, and change the same occurrence to Missed. Fund a reward goal from an available balance using a value larger than the remaining target. | All instruction actions can be reached by scrolling. Revising the occurrence clears its previous bonus. Funding records one debit for the amount applied to the goal. |
| DEVICE-06 Sync and retry | With two signed-in QA devices, sync a new task and confirm its stable identity. Disconnect one, edit a separate task on each device, and reconnect. Edit the same task on both devices while disconnected, reconnect, and refresh twice. Repeat with a temporary server failure on a QA endpoint. | Independent edits converge with no duplicates. A same-record conflict follows the sync contract on both devices. Retrying a failed request converges without losing queued changes or replaying an operation. |
| DEVICE-07 Upgrade and rollback rehearsal | In the previous release populate tasks, a routine, a journal, a reward entry, and Magic Todo steps. Keep a backup. Install the candidate over the previous build with the same application ID and signing identity. Relaunch twice, compare the fixture, and exercise the documented recovery import in an isolated install. | IDs, due dates, selected settings, history, and subtask state are preserved. A second launch introduces no duplicates. Recovery restores the fixture and reports any rejected records. |
| DEVICE-08 Palette and accessibility | Select a different palette. Visit Today, Plan, Progress, More, and their detail routes. Scroll long content, open and close the keyboard, rotate where supported, and navigate back with the OS gesture. Repeat at large system text in light and dark appearance. | The selected wallpaper keeps its crop and viewport position. Today’s tint extends behind its app bar. Controls remain reachable and text stays readable with the keyboard open. |

Record the commit, app version and flavor, device model and OS, screen orientation, text size, network state, fixture version, and Pass/Fail/Blocked for each ID. Attach redacted logs and screenshots for failures, the first failing step, expected and actual behavior, and reproduction frequency. Record which physical devices ran each automated command separately from emulator and host results.
