# Voice Assistant verification report

**Execution date** 8 December 2026, India Standard Time  
**Branch** `master`, with the existing voice integration in the working tree  
**Host** Windows 11, Flutter 3.50.2, Dart 3.14.2, Android SDK 36.0.0  
**Physical device** None. ADB returned an empty device list and Flutter enumerated only Windows and browser targets.

## Results

| Status | Case count |
|---|---:|
| PASS | 6 |
| FAIL | 6 |
| BLOCKED | 10 |
| MANUAL VERIFICATION REQUIRED | 20 |
| NOT EXECUTED | 0 |
| **Total** | **42** |

These counts refer to the case catalog. Suite-level rows and named regressions share evidence. For individual test counts, use the table below. Per-case actual results, elapsed times, and evidence filenames are in the local [runner CSV](runs/20261208-125121-087/case-results.csv).

| Check | Result | Evidence |
|---|---|---|
| Dependency and model preparation | Pub resolved dependencies. The preparation tool verified the public archive and 153.2 MiB of extracted assets against pinned hashes. | `flutter-pub-get.log`, verified model manifest |
| Focused Dart unit tests | 21 passed and 4 failed, all four failures exercising VA_COMMAND_006. | `voice-unit.log` |
| Widget tests | 14 passed, including startup error messaging, pause/cancel, and UI timeout with capture probes. | `voice-widget.log` |
| Full Flutter suite | 95 passed, 4 failed, 1 skipped by the existing opt-in native test condition. The native test ran separately below. | `flutter-full-suite.log` |
| Windows native decoder | 1 passed using real Sherpa ONNX and the public bundled PCM. The fixture verifies decoding, without accessing a physical microphone. | `native-decoder.log` |
| Static analysis | Exited 1 with 28 warnings, 591 information diagnostics, and zero analyzer errors. | `flutter-analyze.log` |
| Default debug and release APK builds | Both exited 1 with the same Gradle 8.14 and Java 25.0.4.1 incompatibility. | `apk-debug.log`, `apk-release.log` |
| APK retry with portable JDK 21 | Both exited 1 after reaching Flutter's Android plugin check. Flutter 3.50.2 requires Gradle 9.3.1 or later and the project pins 8.14.0. No APK was produced or installed. | [Gradle version](runs/jdk21-retry-20261208-125229/gradle-version.log), [debug retry](runs/jdk21-retry-20261208-125229/apk-debug.log), [release retry](runs/jdk21-retry-20261208-125229/apk-release.log) |
| Android integration and installed APKs | Eight Android automated checks and two standalone install checks were blocked. No device commands, audio trials or Android timing measurements were executed beyond device discovery. | `adb-devices.log`, `flutter-devices.log` |
| Manual checks | Twenty cases await a physical device and operator. TTS and partial speech results are outside the implemented feature set. | [Device checklist](DEVICE_VERIFICATION.md) |

## Confirmed defect

The real parser returned add drafts for `Add`, `Create task`, `Rename` and `Complete`, producing the titles `Add`, `task`, `Rename` and `Complete`. The intended result for these incomplete commands is rejection before any saveable draft is generated. All four regression assertions remain active. See the [root cause and recommended fix](FAILURE_ANALYSIS.md).

## Readiness

**Physical Android readiness remains unverified.** The host verified model integrity and native decoding. Align the Flutter/Gradle toolchain before installing either APK. A real device is required to establish microphone permission and capture, end-to-end speech persistence, interruption recovery, release-mode behavior and the 20-command timing results. Resolve the incomplete-command defect and preserve its regression before release sign-off.
