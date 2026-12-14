# Voice Assistant test plan

## Repository and execution flow

| Area | What the repository implements |
|---|---|
| App startup | `lib/main.dart` initializes Flutter and Hive, registers task adapters, and launches `MyApp`. `lib/screens/home_views.dart` provides task navigation and the global offline voice entry. Other task views use the shared form in `lib/widgets/quick_add_task_dialog.dart`. |
| Task form | The form opens `lib/widgets/task_voice_dialog.dart`. It accepts a single add or scoped edit draft, checks the target, and uses `VoiceTaskService.preview` to validate date, duration and phase changes. Form controllers receive the proposed values. The existing form Save action invokes the caller's Hive write. |
| Global voice | `lib/screens/voice_tasks_screen.dart` accepts multiple parsed drafts, resolves an explicit task target, opens review and uses `VoiceTaskService.apply`. It verifies the chosen task fingerprint before an edit or completion. Recurring completion applies to the current occurrence. |
| Capture and UI | `lib/fluttertemplates/ai/voice_assistant.dart` uses `OfflineVoiceService` unless an isolated test injects a capture probe. It tracks preparing, listening, transcribing, cancelling and idle states, limits recording to 30 seconds, and cancels on hidden, paused or detached. The live indicator reads PCM level. Session IDs guard async completion after cancellation or disposal. |
| Android integration | `android/app/src/main/AndroidManifest.xml` declares `RECORD_AUDIO`. `MainActivity.kt` is a standard `FlutterActivity`. The locked `record` 6.2.1 and `record_android` 1.5.2 packages handle runtime permission, native recorder commands over a method channel and PCM delivery over an event channel. The app defines no Android voice channel. |
| Recognition | `lib/services/offline_voice_service.dart` checks permission, copies three pinned model assets to app support, and streams 16 kHz mono PCM16. Stop releases recording and assembles the audio in memory. The silence gate counts audible samples. An isolate runs Sherpa ONNX through Dart FFI and decodes final text with multilingual Whisper Base INT8. English, Hindi and automatic detection are exposed in the UI. Recording is enabled on Android and Windows. |
| Command and persistence | `lib/services/voice_task_parser.dart` interprets a bounded English and Hindi grammar. `lib/services/voice_task_service.dart` previews task changes. `lib/services/hive_service.dart` owns storage, ID-based upsert and recurrence behavior. Audio never enters Hive. Separate explicitly confirmed creates can legitimately produce distinct tasks with the same title. |
| Contracts and logging | Errors return to the assistant UI and leave text entry available. The app presents spoken input as text. There is no TTS engine, streaming partial transcript, hosted recognition service or microphone audio upload in this code path. Logcat and UI error text are evidence for native failures; routine production stage timing is not emitted. |
| Build and network | `android/app/build.gradle.kts` defines the `safe` flavor, one application ID `com.example.momentum` and debug-key signing for release mode in this checkout. Debug and profile manifests include development Internet access. Speech and default task storage are local. Optional cloud sync is gated by `MOMENTUM_CLOUD_SYNC_ENABLED` and is false by default. Google Fonts can still involve network activity elsewhere during app startup. |
| Test layout | Existing tests live in `test/`, including parser, service and real form widget assertions, recording-level math and an opt-in native PCM decoder test. Android integration tests now live under `integration_test/voice_assistant/`. `script/` contains the Windows runner. `tool/prepare_voice_model.py` prepares the verified model. |

## Verification layers and entry criteria

| Layer | Evidence | Limit |
|---|---|---|
| Unit and widget | Real grammar and Dart task rules, fake capture only for isolated permission, state and timer behavior | No Android microphone proof |
| Native decoder on Windows | Real FFI and verified public PCM sample | No microphone, Android packaging or action proof |
| Android typed integration | Real production forms, parser, task service, and isolated Hive storage | Test host screen differs from the app shell and command input is typed |
| Android live integration | Physical audio, recorder, FFI, parser, confirmation, saved task ID and reopened Hive; measures cold/warm initialization, stop-to-final and save time | Android system permission sheets still need an operator |
| Standalone APK | Built artifacts, packaged permissions, matching assets, native binaries and installed debug and release behavior | Release signed with the project's debug key here |
| Manual Android | System settings, external interruptions, physical resource indicators, accents, network transitions, fresh install and upgrade | Record actual result on each tested device and variant |

Use the case catalog CSV for prerequisites, input, steps, success criteria and recommended triage. Use a dedicated phone, synthetic tasks and utterances, complete verified assets, enough storage, an authorized installation, and a known package version. Keep cloud sync off for baseline tests. Separately provision authorized staging for optional sync tests.

For a live run, record device model, Android API, APK digest/version, app state, permission state, network state, case ID, and elapsed time. An automated assertion mismatch is a failure. A build dependency, missing device, or missing operator is a blocker or manual requirement as applicable. Record unsupported partial STT and TTS as outside the feature set. On the test device, collect individual attempts before deciding whether an accent, interruption, or memory observation is repeatable.

Sources for the tooling boundary are the [Flutter integration testing guide](https://docs.flutter.dev/cookbook/testing/integration/introduction), [Android hardware setup](https://developer.android.com/studio/run/device.html), and [Android microphone access behavior](https://developer.android.com/training/permissions/explaining-access).
