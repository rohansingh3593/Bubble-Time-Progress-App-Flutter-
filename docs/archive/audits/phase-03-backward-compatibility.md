# Phase 03 backward compatibility

**Not safe for production upgrades.** The in-place production upgrade paths remain unverified. GitHub reported `develop` at `decca489eac27f1ce5f8add9ea0dff99bf4d166f`, no GitHub releases, and no `android-release-ledger` branch. The APK artifacts located in Actions were synthetic upgrade fixtures. The original key's availability and continuity are unverified. A GitHub signing verification job can check the protected key once a trusted distributed baseline has been established and the owner authorizes the check. [Repository releases](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/releases)

## A. Historical version inventory

These rows are source configurations found in Git history. APK versions, signer fingerprints, binary SHA-256 digests, and distribution channels require the original binaries and distribution records. The source `pubspec.yaml` values do not establish distributed version codes.

| App Version | Version Code | Package ID | Signer Verified | Schema Version | Upgrade Supported | Source |
|---|---:|---|---|---:|---|---|
| 1.0.0 | 1 | `com.example.bubble_time_progress_app` | Unverified | Unconfirmed | Separate Android sandbox | `a64b9fd` |
| 1.0.0 | 1 | `com.example.momentum` | Unverified | 3 | Unverified in-place path | `527defd` |
| 1.0.0 | 1 | `com.example.momentum.production` | Unverified | 3 | Separate Android sandbox | `2f79009` |
| 1.0.1 | 2 | `com.example.momentum` | Unverified | 3 | Unverified in-place path | `7981454` |
| 1.0.1 | 2 | `com.example.momentum` | Unverified | 5 | Unverified in-place path | `99b6b4e`, `4cfea76`, `decca489` |

Android requires the existing application ID and a matching certificate or valid proof of rotation for an in-place update. The production workflow requires strictly increasing version codes and verifies the original pinned signer. A differently packaged installation requires a separate, verified data export and import. [Android app updates](https://developer.android.com/google/play/app-updates)

## B. Upgrade compatibility matrix

| Test ID | Previous Version | Target Version | Installation Status | Data Preservation | Test Result |
|---|---|---|---|---|---|
| BC01 | Oldest supported production release | Signed candidate | Pending trusted APK and authorization | Unverified | Blocked |
| BC02 | Previous production release | Signed candidate | Pending trusted APK and authorization | Unverified | Blocked |
| BC03 | Synthetic A | Synthetic B | Installed in place on API 37 | Manifest and secure credential matched across three cold launches and a fourth after a signer mismatch was rejected | Preliminary pass |
| BC04 | Synthetic B | Synthetic C | Installed in place after the wrong-signer APK was rejected | Manifest and secure credential matched across three cold launches | Preliminary pass |
| BC05 | Synthetic A | Synthetic C | Installed in place offline on API 37 | Manifest and secure credential matched across three cold launches | Preliminary pass |
| BC06 | Interrupted upgrade | Recovery | Local migration failure injection | Original bytes preserved and verified recovery opened in isolation | Host pass. Production device path pending. |

Historical consecutive, skipped-version, offline, pending-sync, large-dataset, and interrupted-restart APK runs are also pending. An APK test starts from the original trusted binary, verifies it unchanged, and installs the exact candidate APK in place on a fresh, explicitly authorized disposable emulator. Each test creates synthetic records through the historical app, exports a read-only baseline, and verifies the same records after at least two cold restarts. For signed production builds, use an approved app export or a read-only sandbox capture from a disposable userdebug test environment that supports the required evidence. Validate secure credential continuity using only synthetic credentials against the staging account. Keep raw database exports and credentials in the restricted test environment. Record schema, stable keys, serialized values, relationship edges, attachment checksums, pending mutations and the exact APK hashes. Compare data separately from the expected schema change and documented attachment relocation. A source build of a historical revision serves as source-level evidence only.

The local synthetic APKs were built during implementation. Stage A predates the final guarded fixture startup, first-frame diagnostics, and a revision slot in the synthetic sync seed. Stage B predates the legacy snapshot fix. Stage C was rebuilt after the fix. The receipts record the exact binary hashes and identify the work as `working-tree`. The CI matrix builds all fixtures from one clean checkout and still needs to run on the reviewed revision.

## C. Data integrity verification

The preliminary offline synthetic run preserved the complete logical manifest across schema 4 → 5 and three cold launches. The manifest includes complete Hive records, stable identities, relationships, and attachment SHA-256 checksums. The secure credential was read and verified separately in the installed app. These results apply to the disposable QA package. Counts and content results for distributed APKs remain unverified. [Offline synthetic receipt](evidence/phase-03/synthetic-direct-offline.json)

| Data Category | Before Count | After Count | Content Verified | Data Loss | Status |
|---|---:|---:|---|---|---|
| Tasks, notes, priority, categories, and dates | 1,501 tasks, 1,492 completed | 1,501 tasks, 1,492 completed | Yes | None observed | Synthetic pass |
| Subtasks and nested relationships | 2 steps, 1 nested | 2 steps, 1 nested | Yes | None observed | Synthetic pass |
| Magic Todo estimates and Focus data | 3 | 3 | Yes | None observed | Synthetic pass |
| Journals and drafts | 2 | 2 | Yes | None observed | Synthetic pass |
| Journey history | 64 | 64 | Yes | None observed | Synthetic pass |
| Productivity statistics and rank | 62 snapshots, 1 rank | 62 snapshots, 1 rank | Yes | None observed | Synthetic pass |
| Rewards, budget, and goals | 2 | 2 | Yes | None observed | Synthetic pass |
| Instructions, recurring schedules, habits, and streaks | 1 instruction, 62 habit and streak records | 1 instruction, 62 habit and streak records | Yes | None observed | Synthetic pass |
| Mottos and profile | 1 motto, 1 profile | 1 motto, 1 profile | Yes | None observed | Synthetic pass |
| Settings, themes, and wallpapers | 4 tracked preference groups | 4 tracked preference groups | Yes | None observed | Synthetic pass |
| Attachments | 3 | 3 | SHA-256 matched | None observed | Synthetic pass |
| Pending synchronization, cloud account, and secure credentials | 2 pending operations, 1 account, 1 credential | 2 pending operations, 1 account, 1 credential | Yes | None observed | Synthetic pass |
| Unknown legacy metadata | 1 | 1 | Yes | None observed | Synthetic pass |

## D. Test execution report

| Test Suite | Total | Passed | Failed | Skipped | Evidence |
|---|---:|---:|---:|---:|---|
| Full Flutter host suite | 341 | 340 | 0 | 1 | `flutter test --no-pub --concurrency=3` on the final source |
| Flutter cloud compatibility | 31 | 31 | 0 | 0 | `flutter test --no-pub test/cloud_sync_test.dart` |
| Backend, recovery, and CI tooling | 101 | 101 | 0 | 0 | Locked Python dependencies, disposable standalone and replica-set MongoDB, Git Bash and JDK |
| Phase 01 and Phase 03 REST source pairing | 1 | 1 | 0 | 0 | Phase 01 client and backend from `860a530`, Phase 03 client and API, and a shared disposable MongoDB database |
| Native Hive migration and recovery focus | 49 | 49 | 0 | 0 | Hive upgrade, task foundation, and recovery import regression suites |
| Dart application analysis | 1 | 1 | 0 | 0 | `dart analyze lib` reported no issues |
| Windows-host synthetic manifest | 1 | 1 | 0 | 0 | Schema 4 → 5, two reopens, 1,501 tasks, three attachments, two pending writes, same-count mutation detection |
| Android preliminary synthetic offline path | 1 | 1 | 0 | 0 | API 37, `adb install -r`, Wi-Fi and mobile data off, three cold launches, identical data digests and verified credentials |
| Android preliminary synthetic consecutive path | 1 | 1 | 0 | 0 | API 37, unchanged first-install timestamp, matching digests across eight launches, and a verified read after Android rejected the mismatched signer. [Consecutive synthetic receipt](evidence/phase-03/synthetic-consecutive.json) |
| Headless Chrome storage smoke | 1 | 1 | 0 | 0 | Compiled Dart storage helpers verified backup checksums and missing-box recovery against IndexedDB |
| Flutter Chrome migration runner | 2 | 0 | 0 | 2 | Compiled, then the local Flutter 3.50.2 iframe timed out before either test ran |
| Flutter web JavaScript release build | 1 | 1 | 0 | 0 | Compiled with local web resources. The SDK's separate WebAssembly dry run produced compatibility warnings. |
| Web release startup in Chrome | 1 | 1 | 0 | 0 | Repository smoke test rendered the first frame in a fresh browser context in 1,983 ms |
| Android identity Gradle tasks | 9 | 9 | 0 | 0 | `safe`, `recovery`, and `upgrade` across debug, profile, and release |
| Android QA command guards | 7 | 7 | 0 | 0 | Mocked adb tests rejected production APKs, non-disposable transports, and unexpected release state changes |
| Disposable signing verifier | 3 | 3 | 0 | 0 | JKS and PKCS12 tests, missing credentials, fingerprint mismatch, and cleanup |
| Historical signed APK upgrades | 8 | 0 | 0 | 8 | No trusted distributed APK or exact signed candidate available |
| Production signing continuity | 1 | 0 | 0 | 1 | Protected credentials require authorization and a trusted baseline |

The source pairing verified a newer client reading tasks from the previous backend, then the previous client replaying an offline edit against the upgraded backend. It checked nested step content, stable record identity, owner isolation, stale revision rejection, and duplicate-free delete replay. The pairing used the older REST client source with current task models and the locked current Python dependencies. The Flutter loopback tests also cover partial snapshots and a backend missing the guarded delete route. Deployed binary and server combinations still require staging validation.

| Failure | Evidence and outcome |
|---|---|
| Insufficient storage | Injected snapshot write failure preserved the source and allowed retry |
| Interrupted migration or a corrupt Hive frame | Native file retained, corrupt frame surfaced as a recovery error, and verified backup reopened in isolation |
| Unsupported records | Existing metadata stays intact. Unsupported task-date rows stop migration before writes. |
| Attachment migration | A host regression seeds an incomplete staging copy and checks retry, retained originals, restored references, and one verified destination file. Actual process termination during a production APK upgrade remains unverified. |
| Failed recovery import | Injected flush failure and interruption at write boundaries preserved original rows and allowed idempotent retry |
| Backend outage | Pending edits survived reopen and replayed after the connection recovered |
| Incompatible signing | Android rejected the differently signed C APK. B reopened with the same data and credential before the correctly signed upgrade. |
| Corrupted migration backup | Checksum validation blocked migration and a verified backup allowed retry |

A higher-version signed rollback release has not been rehearsed. The isolated snapshot restore and the compatible-reader checks cover storage recovery. The production rehearsal still requires the protected release inputs and a verified candidate.

## E. Changed-file summary

| File | Change | Compatibility Benefit | Regression Risk |
|---|---|---|---|
| `lib/services/hive_service.dart`, `test/cloud_sync_test.dart`, `backend/test_sync.py` | Defer pending creates when absence cannot be confirmed and exercise old API shapes | Keeps pending changes replayable and reduces the risk of overwriting an omitted remote task | Creates wait for a complete owner snapshot |
| `.github/workflows/checks.yml`, `tool/ci/start_mongo_replica.sh` | Run MongoDB transaction and Chrome IndexedDB regressions | Exercises interrupted and concurrent migrations against a real replica set and browser | Second disposable database container and browser test execution |
| `lib/main.dart`, `lib/services/hive_migration_backup.dart`, `lib/services/hive_persistence_value.dart`, `lib/services/hive_indexed_db_web.dart`, `lib/services/hive_indexed_db_stub.dart` | Detect missing databases and verify stored migration snapshots | Prevents silent replacement where local evidence remains and detects backup corruption | Legacy backups may require isolated verification before retry |
| `test/hive_upgrade_regression_test.dart`, `test/hive_migration_backup_browser_test.dart`, `test/local_data_regression_test.dart`, `test/run_phase3_regressions.ps1`, `docs/STORAGE_UPGRADE_AND_ROLLBACK.md` | Cover nested links, interrupted writes, and backup recovery | Exercises failure and retry behavior without production records | Fixture and browser availability |
| `.github/workflows/android-upgrade-qa.yml`, `tool/ci/android_upgrade_matrix.sh` | Authorize fresh emulators only, verify APKs, and run consecutive and offline paths | Prevents QA from targeting production and checks data after cold restarts | Emulator connectivity diagnostics can vary by Android version |
| `tool/ci/android_upgrade_fixture.dart`, `tool/ci/android_upgrade_manifest.dart`, `tool/ci/android_upgrade_receipt.py`, `test/android_upgrade_fixture_test.dart`, `test/durable_image_store_test.dart`, `tool/ci/test_android_upgrade_receipt.py` | Seed a broad fixture and enforce complete manifest equality | Verifies values, identities, relationships, checksums, and pending operations | Requires updating fixture expectations when persistence legitimately changes |
| `.github/workflows/production-release.yml`, `tool/ci/production_release.py`, `tool/ci/test_production_release.py` | Stage and pin the exact candidate, then require reviewed historical evidence before promotion | Prevents publishing an unverified or substituted APK and preserves the version ledger | Production setup now requires a trusted APK checksum and per-candidate evidence |
| `android/app/build.gradle.kts`, `android/app/src/safeRelease/AndroidManifest.xml`, `tool/ci/verify_apk.py` | Check variant IDs and verify production package, signer, version, and embedded Git SHA | Detects accidental package or build identity changes before publication | Release builds require a reviewed commit and the original signer |
| `docs/ANDROID_RELEASE.md`, `README.md`, `script/pro.ps1` | Explain and expose explicit staging and promotion | Makes the protected process usable from another computer | Operators need to adopt the two-dispatch release process |
| `docs/PHASE_03_BACKWARD_COMPATIBILITY.md`, `docs/phase03-evidence/` | Record the historical inventory, test results, and sanitized preliminary receipts | Preserves the evidence behind the release decision | Preliminary receipts cannot qualify a production release |

## F. Final evaluation

| Evaluation Area | Previous Rating | Target Rating | Verified Rating | Reason |
|---|---:|---|---|---|
| Backward compatibility | 5/10 | 9+/10 | 9+ unverified | Historical signer, production APK paths, and full before/after evidence unavailable |
| Data integrity | 8/10 | No regression | Historical rating unverified | Source-level verification cannot establish zero data loss across production APKs |
| Security | 8/10 | No regression | Production signing unverified | Protected staging and publication checks require the actual source APKs and authorized signing verification |
| Functional correctness | 7/10 | No regression | Historical rating unverified | Release qualification requires the device matrix and cold-restart evidence |

## G. Release decision and PR summary

**Not safe for production upgrades.** A trusted release inventory is needed for each distribution channel. The release owner must supply the original shipped APKs or the authorized distribution records that locate them. The protected key check and exact-candidate rehearsal then require explicit authorization. Resume production qualification only after passing the historical matrix and approving the evidence in the [Android release runbook](../../operations/android-release.md). Follow the [storage recovery runbook](../../operations/storage-upgrade-and-rollback.md) for failure and rollback rehearsals.

Phase 03 extends the Phase 01 storage and sync safeguards and the Phase 02 identity and ledger controls. CI verifies broader synthetic content and protects publication with candidate-specific historical evidence. Review the migration defaults, staged release promotion, and tests together. `main` and `develop` required no direct changes for this work.
