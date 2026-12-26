# Prepare Momentum for a public Android release

Integration target [main](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/compare/main...release/google-play-readiness). Base `fa661bc2fd08721cf3dd184d3af73f5320f99338`. Review only. Keep the original installed app and its signer untouched. This branch neither registers the public package nor uploads the app.

The branch adds optional authenticated transfers through the Android document picker, protects existing records from accidental replacement and checks for changes between the two exports. It separates the legacy APK, development IDs, synthetic upgrade tests and opt-in Play build. The Play build works without a LAN service and explicitly removes internet access. Local Web remains available in isolated debug builds while encrypted, browser-verifiable pairing is outstanding.

## Review order and file changes

Each linked commit has its exact file list and patch. See [phase evidence](PLAY_PROGRESS.md) for tests and follow-ups.

| Phase | Review focus | Commit |
|---|---|---|
| 1 | Storage, platform inventory and read-only Windows inspection | [0a67a5c](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/0a67a5c5a34e8eafecad0f0b338bef801bae306c) |
| 2 | Hosted tests, native archive, Hive records and Settings | [39125c1](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/39125c1114b718f9dd7c2656209c5e72c880ea1a), [a71da00](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/a71da00e516d290cb2c25b7bcf58bf2b465be2f6) |
| 3 | Restore checks, interruption, serialization, restart and edits | [fd772c3](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/fd772c34c549415e0a1fab657ecc482f19b07870), [85d17b2](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/85d17b2e0566624516a1ddd5627118c23b2835bd) |
| 4 | Variant identity, signer checks and QA safeguards | [83de06c](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/83de06c456b32f62955e9242c843a397390251b5) |
| 5 | LAN boundary, privacy screen and policy | [62f93d0](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/62f93d070f3e195bf39f744d1590503c90808e96) |
| 6 | AAB build, JAR signing, hardware and ABI validation | [7fac2ec](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/7fac2ecfe22a4f2af170841ec3acf957f39d9f7e) |
| 7 | Independent version history, approval checks and owner procedure | [0f25f92](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/0f25f929b5c868534cef78fcae8d036afec36259) |
| 8 | Resizing, persistence, device matrix, release plugin and packaging corrections | [143af21](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/143af2196cddb21cf8779cf5bd04334997039082), [395c701](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/395c7015ea95bff6c714f3f58b9f0025dac61db7) |
| 9 | Store draft, artwork and synthetic phone capture | [da62c81](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/commit/da62c8185ed3f09b49bcf722f41f0a5a128c3834) |
| QA follow-up | Verify preview checksums and install the checked splits on a clean, isolated emulator | [Subsequent changes](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/compare/da62c81...release/google-play-readiness) |

## Decisions before distribution

| Decision | Evidence and blocker | Next action |
|---|---|---|
| Public Android coverage | **BLOCKED**. Test AAB verified for API 24 minimum, target 36 and three ABIs. No brand filters. Physical coverage and Play exclusions unknown. | Check the merged bundle, [device matrix](PLAY_DEVICE_MATRIX.md), Device catalog and pre-launch report for the final ID. |
| Clean installation | **PASS** for synthetic clean storage and cold restarts. **NOT RUN** on a Play installation. | Install on a fresh internal-track device, decline system restore, enter a task offline, restart twice and compare. |
| Play updates | **BLOCKED**. Both synthetic upgrade paths passed. No approved package, delivered signer or Play-to-Play update. | Complete [identity checks](PLAY_IDENTITY.md) and rehearse a higher-code update over the original test installation. |
| Cross-device restore | **PASS** for synthetic records, images and recovery. **NOT RUN** with real Android document providers. | Restore two verified encrypted copies on different QA hardware. Compare every field, reference and image hash after restart. |
| Protected legacy migration | **BLOCKED**. No verified installed ID, signer, export route, second copy or private restore. | Keep the original installation. With separate approval, use [read-only inventory](PLAY_DEVICE_INVENTORY.md). Test a compatible exporter on fixtures before proposing a real update. |
| Internal testing | **BLOCKED** for approval, enrollment, certificates, external version history, protections and verified policy. | Review [release gates and owner configuration](PLAY_RELEASE.md). Require a successful signed receipt before an approved manual upload. |
| Public release | **BLOCKED**. No approval for any distribution. | Complete [listing and account checks](play/store-listing.md), [disclosures](PLAY_PRIVACY.md), track eligibility, pricing, countries and rollout approval. |

## Reproduce without touching a phone

From a new folder in Windows PowerShell with the pinned Flutter SDK, Git, Python 3.12 and a JDK available, use a new checkout. Keep actual backups and keys outside it.

```powershell
git clone --single-branch --branch release/google-play-readiness https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-.git Momentum-Play-Review
Set-Location Momentum-Play-Review
git rev-parse HEAD
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub --reporter expanded test/portable_transfer_test.dart test/portable_records_test.dart test/portable_history_test.dart test/play_resizing_test.dart
flutter test --no-pub --dart-define=PLAY_SHOTS=build/play-shots tool/play_store_shots_test.dart
.\tool\ci\test_powershell.ps1
```

Do not use a phone as the build target. The Play bundle rehearsal uses disposable keys and publishes only its reports. The separate Play readiness workflow publishes a review copy of the artwork and screenshots. Neither is a Play upload. Check each run's exact revision before interpreting its results.
