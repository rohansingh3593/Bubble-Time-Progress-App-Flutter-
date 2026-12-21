# Targeted remediation for F01–F04

The implementation branch is `bugfix/final-audit-findings`. The fetched `develop` baseline was `1f8242613f683cc51df104ae1e7d43243ba51607`. The implementation and local tests used synthetic accounts, disposable MongoDB instances and a disposable Android signing key.

## A. Issue resolution

| Issue | Original behavior | Implemented fix | Verification | Status |
|---|---|---|---|---|
| F01 | Intake accepted pass flags and hashes without the referenced reports. Promotion checked the intake artifact identity. | Intake and promotion verify actual report bytes, the configured producer, independently approved report digest, mandatory cases, expiry and the exact signed candidate. | Baseline missing-report assertion failed. Updated evidence and promotion tests include download interruption. | Local verification passed. Hosted producer and reviewer setup pending. |
| F02 | The job placed production signing credentials in the Flutter and Gradle build environment. | A secret-free job compiles the approved commit. The protected signing job verifies the unsigned artifact and provenance, aligns it and signs it with pinned tools. The draft ledger binds unsigned and signed checksums. | Baseline isolation assertions failed. Real Android Build Tools signed and verified a disposable APK. | Disposable signing passed. Hosted protected signing remains pending. |
| F03 | Production credentials could omit expiry. Revocation required a restart. Secure deletion failure could allow restoration after disconnect. | Production expiry, a bounded legacy transition, file-backed revocation, REST and WebSocket revalidation, and a durable disconnect marker with retry. | Baseline returned HTTP 200 with missing expiry and attempted authentication again after failed secure deletion. Updated tests cover both behaviors and local data preservation. | Backend and Flutter host verification passed. |
| F04 | REST and Flutter buffered an unbounded account snapshot. | Owner-scoped keyset pages have byte limits, signed cursors, a shared revision and an explicit completion signal. Flutter stages rows in a temporary Hive box and validates the sequence before applying changes. Legacy reads have a bounded whole-response contract. | Baseline versioned route returned HTTP 404. Focused MongoDB and Flutter tests cover validation, interruption, revision changes and local recovery. | Functional verification passed in isolated fixtures. See the performance results for measured limits. |

## B. Changed files

| File | Change and reason | Finding |
|---|---|---|
| `.github/workflows/release-evidence.yml` | Accept source report references and use the independent review environment. | F01 |
| `.github/workflows/production-release.yml` | Separate reservation, build, signing and promotion. Supply the evidence policy at promotion. | F01, F02 |
| `tool/ci/release_evidence.py` and `tool/ci/test_release_evidence.py` | Validate reports, producers, approvals and artifacts. Exercise the positive and negative intake cases. | F01 |
| `tool/ci/production_release.py` and `tool/ci/test_production_release.py` | Reverify evidence at promotion and bind approved builds to signed drafts and their ledger entries. | F01, F02 |
| `android/app/build.gradle.kts`, `tool/ci/verify_android_signing.sh`, `tool/ci/verify_apk.py` and `tool/ci/test_android_signing.py` | Build the safe release without signing material and verify the independent disposable signing journey. | F02 |
| `backend/security.py` and `backend/websocket_manager.py` | Resolve expiry and refresh revocation state for active connections. | F03 |
| `backend/main.py`, `backend/database.py` and `backend/task_snapshot.py` | Guard auth at REST boundaries. Read bounded snapshots from the primary and invalidate them on concurrent owner writes. | F03, F04 |
| `backend/test_security.py` and `backend/test_sync.py` | Exercise credential lifecycle, snapshot limits, real MongoDB paging and legacy contracts. | F03, F04 |
| `android/app/src/main/kotlin/com/example/momentum/CloudSyncCredentialStore.kt` and `integration_test/android_secure_credential_test.dart` | Detect failed secure-file cleanup and exercise retry with disposable storage. | F03 |
| `lib/screens/home_views.dart`, `lib/services/hive_service.dart` and `test/cloud_sync_test.dart` | Persist disconnect intent, expose retry, stage validated snapshots and verify storage behavior. | F03, F04 |
| `lib/services/api_client.dart`, `lib/services/cloud_snapshot.dart`, `lib/services/cloud_snapshot_staging.dart` and `lib/services/cloud_conflict_resolution.dart` | Negotiate bounded reads and reuse conflict rules without gathering the entire remote payload in memory. | F04 |
| `tool/performance/backend_snapshot.py`, `tool/performance/client_snapshot.py` and `tool/performance/cloud_snapshot_client_test.dart` | Benchmark real isolated backend and Flutter snapshot journeys. | F04 |
| `tool/ci/live_sync.py` | Let the benchmark use a longer timeout while preserving the normal live regression timeout. | F04 |
| `docs/ANDROID_RELEASE.md`, `docs/PRODUCTION_RELEASE_CHECKLIST.md` and `docs/BACKEND_DEPLOYMENT.md` | Document rollout, evidence and limits. | F01–F04 |
| `graphify-out/` | Refresh code relationships after the changes. | F01–F04 |

## C. Mandatory test cases

| Test IDs | Scenario and expected result | Actual result |
|---|---|---|
| F01-T01, T11 | Approved source and complete verified qualification are accepted. | Passed in intake and promotion fixtures. |
| F01-T02–T04, T08–T09 | Missing, altered, unauthorized, incomplete or expired evidence blocks qualification. | Passed. |
| F01-T05–T07, T10 | Failed case results and evidence for other APKs or commits block promotion. | Passed. |
| F01-T12 | Source download interruption leaves the draft and ledger unpromoted. | Passed. |
| F02-T01–T02 | Unsigned compilation can run without access to the production signing material. | Workflow isolation tests and a clean three-ABI unsigned Flutter release build passed. |
| F02-T03 | Approved unsigned artifact signs and verifies. | Passed with AAPT, zipalign and apksigner 36.0.0 and a disposable key. |
| F02-T04–T07 | Altered APK or incorrect package, reserved version or certificate is rejected. | Passed in provenance and signing regression tests. |
| F02-T08–T10 | Missing approval blocks signing, failure removes temporary credentials, and changed publication bytes are refused. | Passed in local control and failure tests. Hosted approval exercise remains pending. |
| F03-T01–T04 | Valid credentials authorize, and expired or undated production credentials fail outside the approved transition. | Passed including timezone normalization and malformed settings. |
| F03-T05–T06 | Revoking credentials blocks later requests and terminates an active WebSocket. | Passed with the live revocation file fixture. |
| F03-T07–T11 | Disconnect persists across restart, cleanup and marker failures surface, and explicit reconnect can restore access. | Passed in Hive and secure-store fault fixtures. |
| F03-T12–T14 | Pending data survives restart and remains with the original account. Existing valid sessions restore safely. | Passed on host fixtures. |
| F04-T01–T05 | Empty, single and multiple pages are complete, with enforced row and byte limits. | Passed with disposable MongoDB and Flutter fixtures. |
| F04-T06–T10, T19 | Network, duplicate, missing, invalid final page and invalid cursor cases preserve local authority. | Passed. |
| F04-T11–T12, T18 | Addition and deletion invalidate an in-flight owner snapshot, and retry converges. | Passed in concurrent-revision and retry fixtures. |
| F04-T13–T15 | Local changes and offline edits survive an interrupted pull and startup discards temporary staging. | Exercised with the Flutter edit, retry and staging restart fixtures. |
| F04-T16 | Legacy clients receive the existing whole response or an explicit size error. | Passed against both API shapes. |
| F04-T17 | A 50,000-record account completes with bounded responses and intact fields. | See measurements below. |

### Commands and receipts

The initial staged evidence, signing isolation, non-expiring credential, reconnect-after-deletion and missing paginated-route expectations failed against the baseline. An initial backend coverage run passed its functional cases and measured 87.80% branch coverage. Additional tests cover the unreached auth, revocation and cursor failure branches while preserving the 91% floor.

| Execution | Exit | Passed | Failed | Skipped |
|---|---:|---:|---:|---:|
| Full backend with disposable standalone and replica-set MongoDB and branch coverage | 0 | 116 plus 14 subtests | 0 | 0 |
| Backend coverage policy | 0 | 97.22% line and 94.35% branch | 0 | 0 |
| Release evidence focused unittest | 0 | 16 | 0 | 0 |
| Release tooling with Git Bash and JDK, including performance tooling | 0 | 105 plus 105 subtests | 0 | 0 |
| Unsigned Android release build and AAPT/provenance verification | 0 | 1 verified APK | 0 | 0 |
| Android SDK disposable signing and artifact verification | 0 | 1 round-trip | 0 | 0 |
| Android secure credential integration on disposable API 37 emulator | 0 | 1 | 0 | 0 |
| Flutter stale-merge regression isolated on baseline and candidate | 0 each | 1 each | 0 | 0 |
| Final focused Flutter disconnect, pagination, aliases and stale-merge tests | 0 | 16 | 0 | 0 |
| Complete Flutter host suite and result policy | 0 each | 451 | 0 | 1 existing native-only case |
| Opt-in native offline voice test run separately | 0 | 1 | 0 | 0 |
| Flutter application and Magic Todo coverage floors | 0 | App 87.98% line and 74.89% branch, Magic Todo 99.20% line and 97.69% branch | 0 | 0 |
| Scoped Flutter analysis and Dart formatting | 0 each | 0 findings | 0 | 0 |
| Flutter live conflict sync against FastAPI and disposable MongoDB | 0 | 1 | 0 | 0 |
| MongoDB restore drill | 0 | 1 verified restore | 0 | 0 |
| PowerShell launch and cleanup guards | 0 | 3 scripts | 0 | 0 |
| Workflow path check and actionlint 1.7.12 | 0 | 2 workflows linted | 0 | 0 |
| Ruff 0.17.7 and Bandit 1.9.4 | 0 each | 0 findings at the configured thresholds | 0 | 0 |
| Graphify AST update | 0 | 7,341 nodes, 11,412 edges | 0 | 0 |

The Windows backend run used `tool.performance.backend_snapshot.disposable_mongo` for fresh loopback standalone and replica-set instances. Set `MOMENTUM_TEST_MONGO=1`, `MOMENTUM_TEST_MONGO_PORT` to the disposable standalone port and `MOMENTUM_TEST_MONGO_REPLICA_PORT` to the disposable replica-set port for the coverage command. Run these commands after installing the locked backend CI dependencies. On Linux, use `python` for the virtual environment interpreter, `flutter` for the cached Dart and Flutter snapshot wrapper, and the pinned Android SDK tool directory.

```powershell
$py = './.venv_backend/Scripts/python.exe'
$dart = 'C:/development/flutter/bin/cache/dart-sdk/bin/dart.exe'
$flutterTool = 'C:/development/flutter/bin/cache/flutter_tools.snapshot'
$mongodPath = 'C:/Program Files/MongoDB/Server/9.0/bin/mongod.exe'
$env:COVERAGE_FILE = '.dart_tool/final-audit-backend.coverage'
& $py -m coverage run --rcfile=backend/.coveragerc -m pytest -q -rs backend -p no:cacheprovider --junitxml=.dart_tool/final-audit-backend.xml
& $py -m coverage json --rcfile=backend/.coveragerc -o .dart_tool/final-audit-backend-coverage.json
& $py tool/ci/check_test_results.py junit .dart_tool/final-audit-backend.xml --backend-coverage .dart_tool/final-audit-backend-coverage.json
& $py -m unittest discover -s tool/ci -p 'test_release_evidence.py' -v
$env:Path = 'C:/Program Files/Git/bin;' + $env:Path
& $py -m pytest -q tool/ci tool/performance -p no:cacheprovider
& $py tool/ci/test_android_signing.py --build-tools "$env:ANDROID_HOME/build-tools/36.0.0" --platform-jar "$env:ANDROID_HOME/platforms/android-36/android.jar"
& $dart $flutterTool test --no-pub -d emulator-5568 --flavor safe --dart-define=MOMENTUM_TEST_ANDROID_CREDENTIALS=true integration_test/android_secure_credential_test.dart
& $dart $flutterTool test --no-pub test/cloud_sync_test.dart --plain-name 'conflict review refreshes a stale merge and persists the retry' --timeout 75s --reporter expanded
& $dart $flutterTool test --no-pub test/cloud_sync_test.dart test/cloud_snapshot_regression_test.dart --name 'F03|F04|canonical record|ambiguous aliases|duplicate keys|conflict review refreshes a stale merge' --reporter expanded
& $dart $flutterTool test --no-pub --concurrency=2 --coverage --branch-coverage --machine | Tee-Object -FilePath .dart_tool/final-audit-flutter-final.jsonl | Out-Null
$reportText = Get-Content -LiteralPath .dart_tool/final-audit-flutter-final.jsonl -Raw
[IO.File]::WriteAllText((Join-Path (Get-Location) '.dart_tool/final-audit-flutter-final-utf8.jsonl'), $reportText, [Text.UTF8Encoding]::new($false))
& $py tool/ci/check_test_results.py flutter .dart_tool/final-audit-flutter-final-utf8.jsonl --allow-skip test/offline_voice_native_test.dart 'bundled native model decodes a local sample without a speech API'
& $py tool/check_magic_todo_coverage.py coverage/lcov.info --minimum-app-line 87 --minimum-app-branch 74
& $dart $flutterTool test --no-pub --dart-define=RUN_NATIVE_VOICE_TEST=true test/offline_voice_native_test.dart --reporter expanded
& $dart $flutterTool analyze --no-pub lib test integration_test tool
& $py tool/ci/live_sync.py --flutter-sdk 'C:/development/flutter' --mongod $mongodPath --results-dir .dart_tool/final-audit-live-sync
& $py tool/ci/mongo_recovery_drill.py --mongod $mongodPath --output .dart_tool/final-audit-mongo-recovery.json
powershell -NoProfile -File tool/ci/test_powershell.ps1
& $py tool/ci/check_workflow_paths.py
& ./coverage/phase10/actionlint/actionlint.exe .github/workflows/release-evidence.yml .github/workflows/production-release.yml
```

Linux CI equivalents with the disposable MongoDB ports configured as above

```bash
export COVERAGE_FILE=.dart_tool/final-audit-backend.coverage
python -m coverage run --rcfile=backend/.coveragerc -m pytest -q -rs backend -p no:cacheprovider --junitxml=.dart_tool/final-audit-backend.xml
python -m coverage json --rcfile=backend/.coveragerc -o .dart_tool/final-audit-backend-coverage.json
python tool/ci/check_test_results.py junit .dart_tool/final-audit-backend.xml --backend-coverage .dart_tool/final-audit-backend-coverage.json
python -m pytest -q tool/ci tool/performance -p no:cacheprovider
flutter test --no-pub --concurrency=2 --coverage --branch-coverage --machine > .dart_tool/final-audit-flutter-final-utf8.jsonl
python tool/ci/check_test_results.py flutter .dart_tool/final-audit-flutter-final-utf8.jsonl --allow-skip test/offline_voice_native_test.dart 'bundled native model decodes a local sample without a speech API'
python tool/check_magic_todo_coverage.py coverage/lcov.info --minimum-app-line 87 --minimum-app-branch 74
python tool/ci/test_android_signing.py --build-tools "$ANDROID_HOME/build-tools/36.0.0" --platform-jar "$ANDROID_HOME/platforms/android-36/android.jar"
actionlint .github/workflows/release-evidence.yml .github/workflows/production-release.yml
```

The first full Flutter run was stopped after a stale-merge widget timeout led to later tests reopening its leftover Hive boxes. The isolated test passed with both source trees. The fixture now uses unique boxes and explicitly synchronizes the second guarded write and cleanup.

The normal host lane's expected native voice skip passed separately with the installed synthetic PCM fixture. Graphify repaired eight malformed metadata fields and retained one node from a file outside the latest scan. The refreshed graph remains a local workspace artifact.

For F02, the local unsigned build used Flutter 3.50.2, synthetic version `0.0.103+103` and the baseline SHA as fixture metadata. CI remains pinned to Flutter 3.50.3. The command `flutter build apk --flavor safe --release --target lib/main.dart --target-platform android-arm,android-arm64,android-x64 --build-name 0.0.103 --build-number 103 --dart-define=MOMENTUM_CLOUD_SYNC_ENABLED=false` exited 0. Build Tools 36.0.0 verified package `com.example.momentum`, those reserved metadata fields, the expected assets and ABIs, and the unsigned structure. The unsigned APK was 300,953,382 bytes and its SHA-256 was `62d3d6e4fdbff801bdeb24d572ed56bbb9156fb25436caedf6b4852cb6131c2d`. The first compile attempt used an obsolete plugin registrant from the debug build. Running dependency and plugin generation as part of the release build corrected the input.

## D. Security verification

| Control | Before | After | Evidence |
|---|---|---|---|
| Release report authenticity | Operator supplied pass and digest fields. | The report, authorized origin, review and candidate binding must all verify at promotion. | F01 intake and promotion regressions. |
| Signing isolation | Build dependencies could access release keys. | The unsigned job has no production environment or signing secrets. The separate production job verifies provenance and alignment before the signing step. | Workflow tests, actionlint and disposable real-tool signing. [GitHub deployment protections](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments) [Android signing tools](https://developer.android.com/tools/apksigner) |
| Credential lifecycle | Expiry was optional and revocation required restart. | A production expiry or bounded transition is required. The revocation file refreshes during active operation and fails closed when invalid. | Expiry and live REST/WebSocket tests. |
| Disconnect | Failed deletion could leave a restorable credential. | Persisted user intent blocks restoration and cleanup failures remain retryable. | Restart and deletion-failure fixtures. |
| Snapshot authority | A full response was buffered without an aggregate cap. | Owner, revision, cursor and sequence are checked before local reconciliation. | Disposable MongoDB pagination, client fault tests and dataset verification. |

## E. Synchronization performance

The backend comparison uses the exact Git baseline and candidate routes on the same Windows host and disposable MongoDB version. It measures first response and end-to-end API time separately. Traced Python peak covers allocations in the in-process FastAPI and host client, excluding MongoDB process RSS. The separate Flutter host runner measures sampled RSS while reconciling isolated Hive storage. These are loopback measurements. Physical-device release budgets require device measurements.

Backend results on Windows 11, Python 3.12 and MongoDB 9.0.9 use one warmup and three measured scans per mode. Every scan matched the expected owner, record count, order and full JSON contents. Times are medians.

| Tasks | Metric | Before | After | Change |
|---:|---|---:|---:|---|
| 1,000 | Largest response | 444,082 B | 89,197 B | 80% smaller |
| 1,000 | Traced Python peak | 3.83 MB | 0.96 MB | 75% lower |
| 1,000 | First response / full scan | 24 / 30 ms | 30 / 155 ms | 6 / 125 ms slower |
| 10,000 | Largest response | 4,450,432 B | 89,404 B | 98% smaller |
| 10,000 | Traced Python peak | 37.98 MB | 1.07 MB | 97% lower |
| 10,000 | First response / full scan | 124 ms / 0.17 s | 27 ms / 1.42 s | Earlier first response, longer full scan |
| 50,000 | Largest response | 22,296,433 B | 89,610 B | 99.6% smaller |
| 50,000 | Traced Python peak | 189.94 MB | 1.11 MB | 99.4% lower |
| 50,000 | First response / full scan | 874 ms / 1.14 s | 39 ms / 7.86 s | Earlier first response, longer full scan |
| 100,000 | Largest response | 44,603,932 B | 89,611 B | 99.8% smaller |
| 100,000 | Traced Python peak | 379.80 MB | 1.13 MB | 99.7% lower |
| 100,000 | First response / full scan | 7.62 / 9.53 s | 97 ms / 27.17 s | Earlier first response, longer full scan |

The existing compound index served the baseline and paginated queries. Continuation queries examined 200 keys and 200 documents in 1 ms at each dataset size. Baseline reads examined 1,000, 10,000, 50,000 and 100,000 documents in 4, 22, 253 and 4,607 ms respectively. The pagination scan took 5, 50, 250 and 500 responses. After an owner write invalidated a cursor, HTTP 409 led to complete fresh scans in 0.14, 1.52, 12.07 and 42.64 seconds respectively.

For this loopback workload, provisional budgets are a 512 KiB response ceiling, a first response within 200 ms and traced Python allocations under 4 MB. The measured 50,000- and 100,000-row datasets support provisional backend full-scan budgets of 15 and 45 seconds. Additional network and storage time needs measurement on target devices before using these budgets for end-to-end sync.

Flutter 3.50.2 steady-state runs started with matching local Hive tasks and one older note per 1,000 tasks. Each run ended with the expected record count, linked identities, revisions and notes. Sampled peak RSS covers the Flutter test process and the existing local dataset. The first exploratory run used unnormalized local fixtures and is excluded from the comparison.

| Tasks | Metric | Before | After | Change |
|---:|---|---:|---:|---|
| 1,000 | Sampled peak RSS | 199.52 MB | 209.02 MB | 4.8% higher |
| 1,000 | Sync duration | 0.60 s | 1.23 s | 0.63 s longer |
| 10,000 | Sampled peak RSS | 245.02 MB | 221.82 MB | 9.5% lower |
| 10,000 | Sync duration | 3.03 s | 8.01 s | 4.98 s longer |
| 50,000 | Sampled peak RSS | 348.43 MB | 288.61 MB | 17.2% lower |
| 50,000 | Sync duration | 13.15 s | 31.31 s | 18.16 s longer |
| 100,000 | Sampled peak RSS | 478.27 MB | 357.32 MB | 25.3% lower |
| 100,000 | Sync duration | 22.93 s | 53.24 s | 30.32 s longer |

For steady-state Windows host comparisons, provisional budgets are 350 MB peak RSS and 45 seconds at 50,000 tasks, and 425 MB and 75 seconds at 100,000. These allowances account for the resident Hive data and variation on this host. Device cold imports, constrained-memory behavior and slower-network performance remain release qualification targets.

### Reproduce the benchmarks

Windows PowerShell

```powershell
$mongodPath = 'C:/Program Files/MongoDB/Server/9.0/bin/mongod.exe'
$flutterSdk = 'C:/development/flutter'
$baseline = '1f8242613f683cc51df104ae1e7d43243ba51607'
& ./.venv_backend/Scripts/python.exe tool/performance/backend_snapshot.py --mongod $mongodPath --label targeted-remediation --compare-from $baseline --counts 1000 10000 50000 100000 --warmup 1 --samples 3 --output .dart_tool/final-audit-snapshot-benchmark.json
git worktree add --detach .dart_tool/final-audit-base $baseline
Push-Location .dart_tool/final-audit-base
flutter pub get --offline
Pop-Location
& ./.venv_backend/Scripts/python.exe -m tool.performance.client_snapshot --checkout .dart_tool/final-audit-base --flutter-sdk $flutterSdk --mongod $mongodPath --counts 1000 10000 50000 100000 --warm-local --results-dir .dart_tool/final-audit-client-steady-before
& ./.venv_backend/Scripts/python.exe -m tool.performance.client_snapshot --flutter-sdk $flutterSdk --mongod $mongodPath --counts 1000 10000 50000 100000 --warm-local --results-dir .dart_tool/final-audit-client-steady-after
```

Linux

```bash
mongod_path="$(command -v mongod)"
flutter_sdk="$(dirname "$(dirname "$(command -v flutter)")")"
baseline=1f8242613f683cc51df104ae1e7d43243ba51607
python tool/performance/backend_snapshot.py --mongod "$mongod_path" --label targeted-remediation --compare-from "$baseline" --counts 1000 10000 50000 100000 --warmup 1 --samples 3 --output .dart_tool/final-audit-snapshot-benchmark.json
git worktree add --detach .dart_tool/final-audit-base "$baseline"
(cd .dart_tool/final-audit-base && flutter pub get)
python -m tool.performance.client_snapshot --checkout .dart_tool/final-audit-base --flutter-sdk "$flutter_sdk" --mongod "$mongod_path" --counts 1000 10000 50000 100000 --warm-local --results-dir .dart_tool/final-audit-client-steady-before
python -m tool.performance.client_snapshot --flutter-sdk "$flutter_sdk" --mongod "$mongod_path" --counts 1000 10000 50000 100000 --warm-local --results-dir .dart_tool/final-audit-client-steady-after
```

## F. Local data preservation

The F03 disconnect fixture linked an account, disconnected with a failed secure delete, retained a local pending edit and reopened storage. The same record and file were recovered before explicit reconnection.

| Category | Before restart | After restart | Integrity result |
|---|---:|---:|---|
| Tasks | 1 | 1 | Same task identity and offline edit. |
| Journals | 1 | 1 | Same journal content. |
| Managed attachments | 1 | 1 | Original file bytes and reference recovered. |
| Start-screen preference | 1 | 1 | Same preference value. |
| Reward goals | 1 | 1 | Same goal identity, amounts and gallery content. |
| Pending offline operations | 1 | 1 | Original account retains the queued edit through restart. Explicit reconnect permits upload. |

## G. Phases 01–11

| Phase | Current regression evidence | Remaining qualification |
|---|---|---|
| 01 Data integrity | Hive migration and preservation fixtures, MongoDB owner isolation, interrupted snapshot protection. | Genuine in-place upgrade and production-shaped restore. |
| 02 Security | Backend auth and revocation, signing isolation, evidence verification and workflow lint. | Live reviewer policy, exact production certificate and staging transport. |
| 03 Backward compatibility | Legacy REST shapes and Hive storage recovery, disposable migration and staged compatibility tooling. | Previously distributed APK upgrade matrix. |
| 04 Functional correctness | Flutter host flows, backend tests and live Flutter–FastAPI–MongoDB conflict journey. | Release-mode platform acceptance. |
| 05 Error handling | Simulated network, database, secure-storage and source-report failures. | Browser and physical failure injection and delivery of real alerts. |
| 06 Feature completeness | Flutter host feature suite. | Release journeys for platform-only functionality. |
| 07 Code quality | Analyzer, workflow lint and repository path validation. | Fresh hosted pipeline for the reviewed commit. |
| 08 Performance | Comparable backend and host Flutter benchmark and 50,000-record validation. | Representative device and staging workload measurement. |
| 09 UI and UX | Host appearance, navigation, settings and interaction tests. | Physical accessibility and browser review. |
| 10 Test coverage | Host branch coverage and calibrated backend branch coverage gates. | Existing platform instrumentation requirements. |
| 11 Production readiness | Isolated regression, release-policy and disposable signing checks. | Protected hosted intake, build, signing, promotion and operational qualification. |

## H. Ratings

The reference ratings are the reported Phase 11 values. Keep ratings at that baseline until qualification supports a change. Lower backend response and allocation bounds support a narrower performance improvement, while mobile release memory and hosted controls require their own evidence.

| Affected area | Phase 11 | Reassessment |
|---|---:|---:|
| Security | 8/10 | 8/10 |
| Production readiness | 6.5/10 | 6.5/10 |
| Performance | 7/10 | 7/10 |
| Data integrity | 8.5/10 | 8.5/10 |
| Error handling | 8/10 | 8/10 |
| Functional correctness | 8/10 | 8/10 |
| Backward compatibility | 7/10 | 7/10 |
| Test coverage | 8.5/10 | 8.5/10 |

## I. Merge and production gates

**CONDITIONAL APPROVAL.** The local implementation and regression evidence support review of the change. Complete the protected hosted checks for the reviewed commit and the production prerequisites below before using the release path.

Repository inspection found the `release-evidence-review` environment, `ANDROID_QUALIFICATION_PRODUCERS` variable and manual archive branch are absent. The current `Production` environment reports a branch policy and allows administrator bypass. The repository owner must configure independent required reviewers, disable bypass, set approved producers and establish the evidence archive if manual submissions are used. Exact signed evidence from the genuine historical APK matrix, staging, physical devices, performance, recovery, monitoring and rollback remains required. The backend rollout also requires configured credential expiries or the explicit transition deadline and a readable revocation file.
