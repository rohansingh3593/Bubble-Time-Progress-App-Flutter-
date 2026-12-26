# Phase 10 test execution

The pre-change checkout matched fetched `develop` at `d95a18660ed77ce623d437a7ffb669c42bb7d762`. Execution used Windows, Flutter 3.50.2, Dart 3.14.2, Python 3.12, coverage.py 7.13.1 and disposable MongoDB 9.0 on loopback. Hosted jobs pin Flutter 3.50.3 and MongoDB 8.0.18. Raw artifacts are under ignored `coverage/phase10/`. Hosted runs archive their own evidence.

| Suite | Stage | Total | Passed | Failed | Skipped | Wall time | Evidence under `coverage/phase10/` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Flutter unit, widget, semantics and Hive | Before | 422 | 421 | 0 | 1 | 701.09 s | `baseline/flutter.jsonl`, `baseline/flutter.lcov`, `baseline/flutter.status` |
| Flutter unit, widget, semantics and Hive | After | 438 | 437 | 0 | 1 | 1,017.39 s | `final/flutter.jsonl`, `final/flutter.lcov`, `final/flutter.status` |
| Backend, MongoDB, recovery and CI tooling | Before | 122 | 119 | 0 | 3 | 19.55 s | `baseline/backend.xml`, `baseline/backend.log`, `baseline/backend-production-coverage.json` |
| Backend, MongoDB, recovery and CI tooling | After | 150 | 150 | 0 | 0 | 56.57 s | `backend-final/backend.xml`, `backend-final/backend.log`, `backend-final/backend-coverage.json` |
| Live Flutter–FastAPI–MongoDB sync | After | 1 | 1 | 0 | 0 | 37.06 s | `live-sync-final/flutter.jsonl`, `live-sync-final/result.json` |
| Targeted host recovery, Hive and sync | After | 49 | 49 | 0 | 0 | 122.59 s | `host-mutations/healthy.jsonl`, `host-mutations/healthy.status` |
| Windows native speech and synthetic workload | Before | 6 | 6 | 0 | 0 | 500.02 s | `baseline/speech-performance.jsonl`, `baseline/speech-performance.status` |
| Chrome release audit | Before | 3 journeys | 3 | 0 | 0 | 539.04 s including build | `baseline/web-audit/manifest.json`, 23 captures and zero recorded issues |
| Chrome IndexedDB migration test | Before | 0 cases | 0 | 1 load error | 0 | 364.78 s on retry | `baseline/indexeddb.log`, `baseline/indexeddb-retry.log` |
| Chrome IndexedDB direct recovery | After | 4 checks | 4 | 0 | 0 | 18.52 s | `after/indexeddb-recovery-default.json`, `after/indexeddb-recovery-default.status` |
| Chromium release storage workload | After | 4 datasets | 4 | 0 | 0 | 142.72 s retry | `after/storage-web-retry.json`, `after/storage-web-retry.status` |
| Windows device integration | Before | 0 cases | 0 | 1 load error | 0 | 1.60 s runner | `baseline/windows-journey.log` |
| Android isolated Journey | After | 1 journey | 1 | 0 | 0 | 100 s runner | `android/journey-drive.log`, `android/journey-drive.status`, `android/device-verification.json` |
| Android synthetic offline A → C upgrade | After | 1 sequence | 1 | 0 | 0 | About 112 s | `android-upgrade/direct-offline.json`, `android-upgrade/direct-offline.log` |
| Android synthetic consecutive A → B → C upgrade | After | 1 sequence | 1 | 0 | 0 | About 125 s | `android-upgrade/consecutive.json`, `android-upgrade/consecutive.log` |
| Android standalone native Magic Todo | After | 3 rewrites | 3 | 0 | 0 | — | `native-android/fresh/native-regression.json`, `native-android/fresh/model-runs.log` |
| PowerShell guard suites | Before | 3 scripts | 3 | 0 | 0 | — | `baseline/powershell.log` |

Top-level pytest cases exclude subtests, which separately passed 65 before and 75 after. The targeted recovery suite overlaps the full Flutter suite. The opt-in speech case overlaps the host inventory and is counted only once when considering distinct behavior. Chrome journeys and screenshot counts are different measures. There is no combined count across overlapping rows.

The Flutter inventory grew from 164 to 166 widget-harness cases and from 258 to 272 other host cases. The real MongoDB case count grew from six to nine, including both configurations. `coverage/phase10/test-inventory.tsv` records runnable case names and outcomes from the full host and backend machine reports. Earlier Phase 09 evidence records timing-sensitive fixture retries. This run used bounded polling for new async widget assertions. [Previous execution notes](../../archive/audits/flutter-and-sync-qa.md)

The Chromium release workload measured 1,200 samples across 100, 1,000, 5,000 and 10,000 synthetic tasks. It confirmed create/edit state and identity after a storage reopen. The first run produced its report but returned an abnormal exit during browser teardown. A fresh-profile retry on Chromium 156.0.8078.4 completed successfully. The Windows host workload and fixed PCM runs provide diagnostic samples. Comparable timing budgets require matching hardware, SDK and build mode.

Android used a fresh API 37 x86_64 emulator. The runner verified its identity and inspected the freshly built `com.example.momentum.dev` debug APK and signature before installing. The package inventory confirmed only the isolated test app. The Android test runner printed a teardown entry in addition to the journey. The table counts only the journey.

The upgrade matrix used separate fresh API 37 x86_64 emulators and disposable signing for `com.example.momentum.upgrade`. The direct offline A → C receipt preserved the same installation and one full-content digest across four cold launches while migrating Hive schema 4 to 5. The consecutive A → B → C receipt preserved that digest across eight cold launches and verified that Android rejected C signed with a different key before accepting the valid candidate. Each fixture included 1,501 tasks, nested subtasks, three attachments, two pending sync records, unknown legacy records and an isolated secure credential. Each receipt identifies this working tree and the exact synthetic APK and signer digests. Historical production APK validation remains open.

An offline API 37 x86_64 emulator executed the checksum-verified Phase 08 NDK C ABI fixture and the pinned Qwen2.5-1.5B GGUF. Initialization succeeded and three real rewrites preserved the synthetic amount and Friday deadline. The measured diagnostic samples were 0.898 s for initialization and 26.115 s for generation. Full Flutter bridge runs remain a separate acceptance requirement. [Native fixture setup](../../performance/phase08/README.md)

The repository-pinned Ruff, Bandit, actionlint and workflow-path checks passed. Both hash-locked Python dependency audits completed with zero known findings and zero skipped entries across 19 runtime and 29 CI dependency records. OSV reported zero findings for the Dart and browser lockfiles, the pinned Gradle version and the pinned llama.cpp revision. The redacted Gitleaks run scanned 383 reachable commits and found no leaks. The raw reports are in `coverage/phase10/final/`. Hosted pipeline evidence remains pending.

`flutter analyze --no-pub lib test integration_test tool/ci/web/indexeddb_recovery.dart` passed. Direct Dart analysis of the changed Dart files and formatting checks also passed. The graph was refreshed with `graphify update .`. Its log records repaired metadata fields and one previously indexed node retained at the scan boundary.

An intermediate post-change host run compiled an earlier conflict fixture before its fake-clock wait was fixed. That attempt was stopped after the focused reproduction identified the harness issue. The final full run used the corrected fixture. The execution totals omit that superseded attempt.

## Reproduce

Run the host commands before and after the patch with the same Flutter SDK. Use a fresh output directory for each run, and collect stdout as JSONL with the shell's normal failure propagation.

```sh
flutter pub get
mkdir -p coverage/phase10/repro
flutter test --no-pub --concurrency=2 --coverage --branch-coverage \
  --coverage-path=coverage/phase10/repro/flutter.lcov --machine > coverage/phase10/repro/flutter.jsonl
python tool/ci/check_test_results.py flutter coverage/phase10/repro/flutter.jsonl \
  --allow-skip test/offline_voice_native_test.dart 'bundled native model decodes a local sample without a speech API'
python tool/check_magic_todo_coverage.py coverage/phase10/repro/flutter.lcov \
  --minimum-app-line 87 --minimum-app-branch 74 --json coverage/phase10/repro/flutter-coverage.json
flutter analyze --no-pub
python tool/ci/check_dart_format.py
```

Run the backend suite with the pinned Python dependencies and Git Bash/JDK on `PATH`. Supply disposable standalone and replica-set instances bound on loopback. The hosted recipe provisions the standalone service in the job container and the replica with `tool/ci/start_mongo_replica.sh`. On Windows the recorded run launched MongoDB with fresh `--dbpath` values, and initialized the replica with `replSetInitiate` before running pytest. Tests use unique synthetic databases and verify the expected server topology.

```sh
python -m pip install --require-hashes --only-binary=:all: -r backend/requirements.txt -r backend/requirements-ci.txt
export MOMENTUM_TEST_MONGO=1 MOMENTUM_TEST_MONGO_PORT=27017 MOMENTUM_TEST_MONGO_REPLICA_PORT=27018
export MONGO_URL='mongodb://127.0.0.1:27017/?serverSelectionTimeoutMS=3000'
export MONGO_DATABASE=momentum_phase10_repro
export COVERAGE_FILE=coverage/phase10/repro/.coverage
python -m coverage run --rcfile=backend/.coveragerc -m pytest -q backend \
  tools/data_recovery/test_recover.py tool/ci tool/performance --junitxml=coverage/phase10/repro/backend.xml
python -m coverage json --rcfile=backend/.coveragerc -o coverage/phase10/repro/backend-coverage.json
python -m coverage xml --rcfile=backend/.coveragerc -o coverage/phase10/repro/backend-coverage.xml
python tool/ci/check_test_results.py junit coverage/phase10/repro/backend.xml \
  --backend-coverage coverage/phase10/repro/backend-coverage.json
```

| Platform or tool | Reproduction command or job |
| --- | --- |
| IndexedDB migration | `flutter test --no-pub --platform chrome --reporter expanded test/hive_migration_backup_browser_test.dart` |
| Direct IndexedDB recovery | `python tool/ci/web/indexeddb_recovery.py`. Use `--dart` or `--chrome` to select an executable. The runner compiles the fixture, starts a fresh Chrome profile at a disposable loopback origin and emits four checks as JSON. |
| Live Flutter/FastAPI | Install the locked backend test dependencies, then run `python tool/ci/live_sync.py --results-dir coverage/phase10/live-sync-local`. If needed, use `--mongod` to select an installed server. CI uses its disposable loopback server with `--mongo-port 27017 --results-dir ci-results/live-sync`. The runner creates a unique fixture database and drops that database on completion. |
| Chrome release | `flutter build web --no-pub --release --no-web-resources-cdn --dart-define=MOMENTUM_CLOUD_SYNC_ENABLED=false --output=coverage/phase10/repro/web-build`. Install locked Playwright with `npm ci --prefix tool/ci/web --ignore-scripts --no-audit --no-fund`, then set `MOMENTUM_AUDIT_JOURNEYS=1` and `MOMENTUM_BUILD_COMMIT` to the tested revision and run `node tool/ci/web/ui_audit.mjs coverage/phase10/repro/web-build coverage/phase10/repro/web-audit`. Set `CHROME_EXECUTABLE` to the installed browser if discovery fails. |
| Chrome release IndexedDB performance | `flutter build web --no-pub --release --no-web-resources-cdn --no-wasm-dry-run --target tool/performance/web_release.dart --output coverage/phase10/repro/storage-web-build --dart-define=MOMENTUM_PERF_COMMIT=d95a18660ed77ce623d437a7ffb669c42bb7d762 --dart-define=MOMENTUM_PERF_FLUTTER_VERSION=3.50.2 --dart-define=MOMENTUM_PERF_DART_VERSION=3.14.2`, then `node tool/ci/web/storage_performance.mjs coverage/phase10/repro/storage-web-build coverage/phase10/repro/storage-web.json`. Use the tested commit and local SDK versions for new measurements. |
| Windows release and device integration | `flutter build windows --no-pub --release` and `powershell -File tool/ci/windows_smoke.ps1` in a clean runner. Run `flutter test --no-pub -d windows --machine integration_test/journey_persistence_test.dart` with the Windows toolchain. |
| Windows native speech and performance | `python tool/prepare_voice_model.py` then `flutter test --no-pub --machine --dart-define=MAGIC_PERF_VOICE=true --dart-define=RUN_NATIVE_VOICE_TEST=true tool/performance/windows_host_test.dart test/offline_voice_native_test.dart`. Use the expanded reporter if feeding `tool/ci/report_performance.py` directly. |
| Windows native Magic Todo | Use the `native` job in `checks.yml`. It builds the pinned llama.cpp bridge and passes the checksum-verified GGUF fixture to `integration_test/magic_todo_native_test.dart`. |
| Android standalone native Magic Todo | Stage the checksum-verified benchmark executable, native library and pinned GGUF using `coverage/phase10/native-android/fresh/run.ps1` on a free, disposable emulator host. The measured invocation used `python tool/performance/model_runs.py --trials 1 android emulator-5586 --disposable`. |
| Android acceptance | Run the `android-acceptance` job in `checks.yml`, including `bash tool/ci/android_acceptance.sh` on its disposable emulator. The local case built `flutter build apk --debug --flavor safe --target-platform android-x64 --target integration_test/journey_persistence_test.dart`. After verifying the disposable serial, package ID, debug flag and signature, it ran `flutter drive --no-pub --debug -d emulator-5578 --flavor safe --driver integration_test/voice_assistant/driver.dart --target integration_test/journey_persistence_test.dart --use-application-binary coverage/phase10/android/journey-safe-debug.apk --no-dds`. |
| Synthetic APK upgrades | Run `android-upgrade-qa.yml` on a disposable emulator. The `consecutive` job checks A → B → C and wrong-signer rejection. The `direct-offline` job checks A → C while disconnected. Local reproduction scripts and generated artifacts are in `coverage/phase10/android-upgrade/`. A manual run uses `tool/ci/android_upgrade_matrix.sh` with a fresh verified `MomentumUpgrade` AVD, the independently signed stage APKs, the disposable signer fingerprint and a new receipt path. |
| Release tooling and security | `powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci/test_powershell.ps1`, `python tool/ci/check_workflow_paths.py`, `actionlint -color`, plus the `security` and `release-preflight` jobs in `checks.yml`. |

## Controlled defect injection

Each mutation ran in an ignored source copy. Clean controls passed. The table records assertion failures caused by intentionally modified logic.

| Mutation | Detection | Evidence under `coverage/phase10/` |
| --- | --- | --- |
| Remove the REST revision predicate | A stale replay returned 200 where the contract requires 409 | `backend-mutations/` |
| Reject a retryable competing insert immediately | A same-identity request returned 409 where the retry should converge and return 200 | `backend-mutations/` |
| Accept an existing attachment with corrupt bytes | Recovery failed the digest and retained-reference assertions | `host-mutations/mutant.jsonl` |
| Skip Hive schema bounds validation | Both negative and future schema cases failed | `host-mutations/mutant.jsonl` |
| Disable the concurrent import guard | The second reviewed import proceeded while the first was in progress | `host-mutations/mutant.jsonl` |
| Accept duplicate cloud keys | The snapshot identity contract failed | `host-mutations/mutant.jsonl` |

The temporary mutations cover selected high-risk guards. Date boundaries, reversed authorization and reward arithmetic were outside this mutation sample.

## Regression defect report

| Issue | Severity and reproduction | Correction | Status |
| --- | --- | --- | --- |
| P10-01 Chrome IndexedDB test loading timeout | Platform qualification gap. Run the targeted browser command on Windows with Flutter 3.50.2. Chrome CDP remained responsive while the test iframe stalled before any assertion. | Repeated with a fresh Chromium profile. A direct Chrome regression verified snapshot reuse, complete restoration, corrupt-backup protection and missing-active protection through a separate compiled path. | Direct recovery passed. Stock test loader still open. |
| P10-02 Windows device test build blocked | Platform qualification gap. `flutter test -d windows` found no suitable Visual Studio toolchain. | Added the isolated journey to the hosted Windows job. | Hosted run pending |
| P10-03 Local signing test preconditions | Three baseline signing cases skipped because Git Bash was absent from `PATH`. | Exposed Git Bash and JDK 21 to the after run. | All signing cases passed in the after suite |
| P10-04 New widget fixture synchronization | Harness-only. Early focused runs reached incomplete fake-clock work while waiting for real I/O, and a lazy Journey row needed scrolling after month movement. | Wait on settled state, advance the widget clock during I/O, scroll to the row and dispose the semantics handle. | Corrected focused scenarios passed |
| P10-05 Local APK build reused a debug plugin registrant | The first local synthetic release build used `--no-pub` after a debug integration build. Its ignored Android registrant still referenced the debug-only test plugin. | Reran with the existing workflow's dependency and registrant generation. | All three fresh APKs built and both upgrade sequences passed |

The added tests exercised genuine failure paths and detected the controlled defects above. No production code correction was required for those scenarios.
