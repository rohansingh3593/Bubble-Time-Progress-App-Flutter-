# Google Play engineering evidence

These phase notes cover the review branch. A successful test applies only to the tested artifact. Use the preceding commit in the linked branch history as the starting point for each change.

## 1 · Device support and data inventory

Base `fa661bc2fd08721cf3dd184d3af73f5320f99338`. **PASS** for source inventory. [Device support and CI](PLAY_ANDROID_BASELINE.md), [Hive and image inventory](PLAY_STORAGE_INVENTORY.md) and [Windows read-only tool and instructions](PLAY_DEVICE_INVENTORY.md) describe the evidence. The synthetic PowerShell test is included in tool/ci/test_powershell.ps1. No writes to a phone, package or signing configuration.

**PASS** for 140 Python tests and 152 subtests in tool/ci, tools/data_recovery and tool/performance/test_android_safety.py using local pytest 9.1.1 and defusedxml 0.7.1. The workflow paths check passed. **NOT RUN** for PowerShell locally. **BLOCKED** for installed identity, Play ownership, signer continuity and actual device support. Keep the source installation intact. Next, implement portable backup on isolated data.

## 2 · Portable Android backup

Base `0a67a5c`. The branch now has isolated Play readiness checks. The Windows synthetic inventory assertions passed in the first run, but the expected bad-signer fixture leaked exit code 1 to the runner. The test now restores the prior exit code. Flutter analysis and existing upgrade tests passed before adding the new transfer code.

Settings → Backup and restore uses two user-selected local documents, a separate random recovery key, a verified snapshot of live records, and authenticated encryption. Keep the two copies on independent storage media. Each is reopened and compared. Two distinct URIs cannot prove the media are independent. Keep the key elsewhere. Never send the key or backups to support. The process never packages model caches. Reimport optional personal model files separately.

**PASS** for the host Java format test with a 48 MiB heap, two independently encrypted copies, rejected damage and failed extraction cleanup. **NOT RUN** locally for Flutter and the physical Android file picker. **BLOCKED** for a backup from an existing installation. New source does not give a separately installed app access to its data. Restore only targets a clean planner. The original copy remains essential. Next, exercise the snapshot and import flow across isolated stores.

## 3 · Restore integrity

Base `a71da00`. [Flutter on the first transfer commit](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51991994229) passed analysis but **FAIL** for three dialog timeouts and formatting. The busy indicator now waits for approval to finish. Restoring new data discards old editors. The service serializes profile, Journal and Journey writes with the snapshot, rechecks for intervening edits after the second picker, and refuses a partial match against a populated target.

**PASS** for Java archive tests on a 48 MiB heap, including low disk and interrupted provider writes, authentication failures, staging cleanup and retry. The portable Dart suites exercise all schema markers, long histories, typed steps, different storage roots, repeat restore, edits and journal rollback. They simulate Android document selection. They cannot establish a historical APK's actual bytes or a working recovery on someone's phone. **BLOCKED** for private verification. Do not change the source installation. Next, confirm isolated test results and guard variant selection.

[Run 51992578923](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51992578923) at `fd772c3` passed the analyzer, all 49 Flutter tests, Java and PowerShell. **FAIL** limited to formatting two new test files. Follow-up formats the suites and checks for edits between picker calls, extra target records and persistence of a local edit after a second restart.

## 4 · Isolated package choices

Base `85d17b2`. See the [variant and signing matrix](PLAY_IDENTITY.md). Gradle and the manifests keep the existing launcher and production ID unchanged. The distinct Play flavor requires an explicit mode and ID. The base-split verifier checks package, version, commit and delivered signer. PowerShell and Linux QA restrict their operations to development fixtures and reject protected installations.

**PASS** for the local Python run after the identity changes, 142 tests and 168 subtests. **BLOCKED** for permanent identity, true signing continuity, version history and Play acceptance. No default public ID, signing credential or owner approval has been assumed. Next, enforce the public networking boundary and prepare the privacy disclosures.

[Run 51992810337](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51992810337) on the Phase 3 follow-up passed all 50 Flutter cases, analysis, formatting, Java and Windows tests. This is synthetic evidence for transfer integrity.

## 5 · Offline privacy boundary

Base `83de06c`. The release UI and server both block plaintext Local Web. The Play manifest explicitly removes network permissions and disables cleartext traffic. The daily trackers remain available. Local Web remains a debug-only tool for isolated synthetic testing. No cloud service has been added. Device and profile selection in the Windows guard also rejects multiple transports and no longer uses a real test driver in the synthetic guard tests.

Android Play Settings contains an offline policy and an optional user-initiated browser link. See the [policy worksheet](PLAY_PRIVACY.md) and [HTML draft](play/privacy.html). **BLOCKED** for verified publisher, support details, live public policy URL, policy declarations and encrypted laptop pairing. Do not enable a LAN server in a public release until its client trust and transport are independently tested. Next, inspect a disposable Play-shaped bundle and its merged permissions.

**PASS** for [Phase 4 Windows and Flutter checks](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51993018832), hosted-runner guard syntax and 11 mocked preflight scenarios. The local Python suite including the Play overlay passed 143 tests and 168 subtests.

## 6 · Bundle rehearsal

Base `62f93d0`. [Phase 5](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51993261314) passed analysis, 98 Flutter tests including the Local Web debug suites, Java and Windows tests. **FAIL** limited to Dart formatting of the policy. Applied the SDK formatting here.

The main manifest makes camera, microphone, Wi-Fi and touch optional. The manual input path runs independently of the speech model, and failures no longer suggest reinstalling. The Play rehearsal workflow builds the opt-in Play variant with a disposable ID, pinned Flutter, Android NDK, approved source SHA and checksummed voice assets. The CI scripts check unsigned input, authenticated JAR payloads, merged manifest, native libraries, hardware filters and APK splits. The workflow retains only sanitized reports for 7 days.

**PASS** for three signing test groups with a synthetic AAB and temporary credentials. The signer verifies every payload and rejects changed, unsigned or mismatched inputs. **NOT RUN** for a protected production build, a real Play signature or a Play-delivered APK. Examine the disposable reports before a release decision. Treat an unexpected permission, missing ABI, misalignment or excessive download as blocking. Next, separate Play version reservations and approvals from legacy distribution.

## 7 · Repeatable, approval-gated release

Base `7fac2ec`. [Phase 6 checks](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51993566503) passed Windows, Java, Flutter tests, analysis and formatting. The [separate AAB rehearsal](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51993566602) has its own result. The manual workflow, play_ledger.py and [owner instructions](PLAY_RELEASE.md) use a per-ID version ledger. The new Play flow signs only after protected approval and validates artifact identity again. It never uploads to Play. Legacy automatic draft requests now require explicit opt-in. No server settings were changed.

**PASS** for workflow reference checks and 159 Python tests with 226 subtests, including certificate pinning, duplicate requests, consumed reservations, wrong commits, lost acknowledgments and retries. **BLOCKED** for actual protection rules, account evidence, highest versions, production approval and credentials. No production jobs have been started. Next, run broader candidate QA and inspect actual device coverage.

## 8 · Device QA and build corrections

Base `0f25f92`. The [first Android rehearsal](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51993566602/job/160757184224) **FAIL** at compilePlayReleaseJavaWithJavac. With --no-pub, Flutter's pre-existing plugin registrant still referenced the development-only integration test plugin. The bundle now follows the existing release APK workflow and regenerates release plugins. The build checks for tracked changes afterward, including lockfile drift. Both verification runners provision Android Build Tools 36.0.0. A protected release now also requires the disposable rehearsal. The ledger rejects a new signing attempt for an already recorded candidate. Quarantine signed artifacts of failed runs.

The [device matrix](PLAY_DEVICE_MATRIX.md) distinguishes planned targets from tested configurations. New tests cover cold opens, multilingual data and resizing. **PASS** for the repeat local 159 Python tests and 226 subtests. Hosted Windows and Flutter [checks on 0f25f92](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51993971538) passed. **NOT RUN** for physical devices and Play tracks. Next, inspect hosted build evidence and prepare the store review kit.

### 8a · Inspect the actual build

Base `143af21`. [Targeted checks](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51994391557) **PASS** for 100 Flutter tests, resizing, Java and Windows. [Full Flutter host tests](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51994397544/job/160759949748) **PASS** for 432 tests and one expected native-model skip. Line coverage 87.89%, branch 74.69%. The Windows speech job exercises the model separately. The analyzer, generated code, workflow, security, web and Windows jobs passed for this PR revision.

[Bundle compilation](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51994391563/job/160759766839) **PASS** for an unsigned 262.6 MB disposable AAB after release plugin regeneration. The job then reported **FAIL** because Flutter corrected the tracked Gradle wrapper's executable bit. The wrapper now has its proper Git mode and the clean source check remains intact. The prior unsigned file was never released. AAB file size is different from the compressed download size per device.

The verifier now accepts only the exact tracked voice notices alongside the pinned models. Per [Play Console size limits](https://support.google.com/googleplay/android-developer/answer/9859372?hl=en), the single base module has a 500 MB compressed limit. The 200 MB mobile download threshold is a warning. Confirm final sizes in Play Console. **PASS** locally for 160 tests and 226 subtests. Recheck signed disposable splits on the new revision. No actual Play delivery is proven by local APK generation.

## 9 · Store review kit and release decision

Base `395c701`. The [store listing](play/store-listing.md) includes a 75-character short description, full listing, tester notes and account checklist. The existing 512 × 512 M artwork matches the Android launcher. The new feature JPEG was checked at 1024 × 500. The Play readiness workflow renders three phone preview images from real Flutter widgets with synthetic data. Review the generated images against the signed candidate before use.

**BLOCKED** for Console access, Device catalog, pre-launch reports, signed delivery, real-device results, public policy, account verification, closed testing where applicable, pricing, countries and owner authorization. See the [review summary and decision table](PLAY_REVIEW.md). This review does not grant permission to update a real installation, change server rules, merge or publish. For new runs inspect the branch's latest Actions results before relying on previous evidence.

### QA follow-up · Test the actual APK set

Base `da62c81`. **PASS** for [host tests](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51995398858/job/160763103287), 432 passed and one expected native-model skip. Line coverage 87.91%, branch coverage 74.72%. [Focused checks](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51995392240) passed, including 100 Flutter tests. All five checksums matched in the downloaded preview. Visually reviewed three 1200 × 2400 phone renders. Workflow validation reported **FAIL** for a ShellCheck warning in the preview checksum step. Added the end-of-options delimiter. [Synthetic upgrades](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51993980871) at 0f25f92 passed both direct offline and consecutive scenarios.

The disposable Play rehearsal now passes only verified x86_64 splits to a fresh hosted AVD on the same runner. The test requires a sole emulator transport, a single profile, a clean package inventory, the exact checkout, split digests and temporary certificates before install. It runs the ordinary release UI without granting any runtime permissions and checks for a newly typed task after two restarts. The emulator receipt and split report are separate. Require both before crediting an install. **PASS** for 164 Python tests with 241 subtests, including mocked refusal checks. **BLOCKED** for real Play delivery and access to the private legacy installation.

**PASS** for the [disposable bundle](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51995392229) at `da62c81`. Verified the downloaded [reports](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51995392229/artifacts/17930828244) against the Actions archive digest. Flutter 3.50.3, Dart 3.14.3, Temurin 21.0.13.1, Android Build Tools 36.0.0 and bundletool 1.18.3. Disposable signed AAB SHA-256 `f896cc4f66ce78162ef7bc2e0fa91c0e4162461a2d8d3f881588bd4a704e769c`. The base manifest declares API 24 through target 36 and no maximum. Only audio recording and the app's signature-protected receiver permission were present. Voice checksums, optional hardware and the private-path check passed. Each API 35 device specification selected two APKs and six native libraries. 64-bit ELF alignment and the 16 KB APK zipalign check passed. Estimated compressed bytes were 165,860,990 for ARM64, 164,477,801 for ARMv7 and 167,384,702 for x86_64. This run verified packaging. Use a subsequent rehearsal for device execution. Production signing and Play delivery are **NOT RUN**.

[Repository checks on da62c81](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51995398858) passed Android acceptance, Windows launches and native model checks, web startup, code generation and security checks. The repository gate failed on the checksum lint issue above. The legacy temporary release preflight was skipped. Check the next workflow run for the lint correction.
