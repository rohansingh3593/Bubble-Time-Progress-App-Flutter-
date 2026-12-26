# Android baseline before Google Play changes

Phase 1 covers [main at fa661bc2fd08721cf3dd184d3af73f5320f99338](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/fa661bc2fd08721cf3dd184d3af73f5320f99338). This commit already contains develop at `d85029437c094323dd54bbfb50ca293d3c20def1`. No second merge is needed. Recheck every item against the candidate before release.

## Device support

**Proposed minimum is Android 7.0 (API 24).** The project inherits minimum 24, compile 36 and target 36 from [Flutter 3.50.3](https://github.com/flutter/flutter/blob/3.50.3/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt). Target API 36 meets the reviewed [phone/tablet target policy](https://support.google.com/googleplay/android-developer/answer/11926878?hl=en). An older supported Android device can run an app that targets a later Android version.

| Inputs at this commit | Minimum SDK observed in upstream source |
|---|---|
| [file_selector_android 0.5.2+11](https://github.com/flutter/packages/tree/file_selector_android-v0.5.2+11/packages/file_selector/file_selector_android/android), [image_picker_android 0.8.13+25](https://github.com/flutter/packages/tree/image_picker_android-v0.8.13+25/packages/image_picker/image_picker_android/android), [flutter_plugin_android_lifecycle 2.0.35](https://github.com/flutter/packages/tree/flutter_plugin_android_lifecycle-v2.0.35/packages/flutter_plugin_android_lifecycle/android) | 24 |
| [record_android 1.5.2](https://github.com/llfbandit/record/blob/0c7f4cd060735b35a30044c7634e755cf64e5772/record_android/android/build.gradle) | 23 |
| [path_provider_android 2.3.1](https://github.com/flutter/packages/blob/path_provider_android-v2.3.1/packages/path_provider/path_provider_android/pubspec.yaml) via [jni_flutter 1.1.0](https://github.com/dart-lang/native/blob/jni_flutter-v1.1.0/pkgs/jni_flutter/android/build.gradle) | 21 for the JNI bridge |
| [sherpa_onnx Android 2.0.4](https://github.com/k2-fsa/sherpa-onnx/tree/v2.0.4/flutter) ARM32, ARM64 and x86-64 packages | 21 each |

The legacy APK workflow selects [Flutter release architectures](https://docs.flutter.dev/deployment/android) `armeabi-v7a`, `arm64-v8a` and `x86_64`. A locked 32-bit x86 speech dependency alone does not provide a Flutter release engine for that ABI. Voice model files are assets. Test the engine and speech libraries on each supported ABI. Gradle also permits optional native libraries from `MOMENTUM_MAGIC_ANDROID_LIBS`. Verify the actual contents, source and compatibility of any supplied binaries.

**NOT RUN** — Inspect the merged release manifest, transitive native dependencies, 16 KB page-size compatibility, device splits, available storage and memory usage on the candidate. Confirm API 24 through current Android on representative physical devices and emulators. Keep manual task creation independent of voice input. Android's [feature filtering](https://developer.android.com/guide/topics/manifest/uses-feature-element) can infer a required microphone from RECORD_AUDIO in the baseline manifest. Declare optional hardware explicitly and review the Play Device catalog for additional exclusions.

## Hosted evidence at the base commit

- **PASS** — [Repository checks](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51981274750) completed successfully, including the [API 35 x86_64 emulator acceptance job](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51981274750/job/160718110418) on the safe debug package. This is evidence for that one configuration.
- **PASS** — [Security job](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51981274750/job/160718063432) configured the pinned llama.cpp revision `7b923e60af99239b876f33c192b736623ab573cf`. The bridge forces RPC, dynamic backend loading and the server off and fails configuration if an RPC target is present. The audit recorded only the two scoped RPC exclusions CVE-2026-155920 and CVE-2026-158483, with zero unresolved advisories. The [Windows native job](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51981274750/job/160718110455) compiled and tested that bridge. Preserve the exact revision and target checks. Re-evaluate exclusions on every change and keep other advisories blocking. Inspect Android native binaries independently before distribution.
- **NOT RUN** — Temporary signing preflight and [production draft request](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51982926349) were skipped. The nine visible Actions artifacts were test reports. No signed release candidate was established.
- **BLOCKED** — Main and develop were reported unprotected. The Android release ledger branch was absent and the GitHub release list was empty. Neither fact establishes distribution history outside GitHub. The baseline release workflow stages a signed APK. Confirm production environment approvals, tag rules, protected ledger and trusted version and signer records before using it. Review the automatic draft trigger before enabling protection. Verify Play listing ownership and signing independently.

## Device isolation

| Runner | Baseline behavior and required boundary |
|---|---|
| `tool/ci/android_acceptance.sh` | Uses emulator-5554, checks emulator flags and the development APK, rejects the legacy production package, and can uninstall `.dev` between suites. Use exclusively on a fresh, disposable CI emulator. A port number cannot establish ownership. |
| `tool/ci/android_upgrade_matrix.sh` | Checks an authorized named disposable AVD, initial packages, fixtures and signer. Uses replacement installs on `.upgrade`. Reserve a new empty AVD for each sequence. |
| `script/VoiceAndroidQa.psm1` | Verifies emulator, APK ID and hash. Flutter drive uses the verified binary and keep-app-running. It compares production metadata after launch but can accept an emulator containing production data. Keep this runner off any such emulator. Never upload its local package inventory. |
| `local_testing/scripts/android_common.ps1` | Writes isolated test data to a registered QA AVD with an ownership marker. Never repurpose these operations to read or overwrite a personal database. |

For each run require a positively identified disposable target with no real records, including retained packages and other profiles. Reject both the legacy and any new public ID. Recheck before writes and compare protected package state after teardown. A new public ID requires updating all guards before enabling automated installs. No personal device was accessed in this audit.
