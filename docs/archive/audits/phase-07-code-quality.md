# Phase 07 code quality

Baseline `0f72d17e57546ebfd0a416b8b2de79bb1836a805` matched the fetched `develop`
ref. The implementation is on `feature/code_quality`. Flutter validation used
Flutter 3.50.2 and Dart 3.14.2 locally. CI pins Flutter 3.50.3. Backend validation used the existing hashed locks
and disposable MongoDB 9.0.9 standalone and replica-set instances.

The refactoring order followed the risk of changing persisted behavior. First
establish the host, backend, and storage baseline and characterize mixed-task
scoring across a cold open. Then extract pure scoring and remote snapshot
validation and isolate schema upgrade code behind the existing box owner.
Consolidate calendar editor and summary logic after comparing call sites.
Move backend lifecycle, schedule rules and owner migration in parallel with
OpenAPI and database regression checks. Defer runtime and toolchain migrations
that require their own compatibility criteria.

## A. Baseline comparison

| Metric | Before | After | Difference | Evidence |
|---|---:|---:|---:|---|
| Source inventory | 264 files, 75,944 lines | 275 files, 76,221 lines | +11 files, +277 lines | Git inventory including native code, tests and tooling |
| Largest service, HiveService | 4,200 lines | 3,623 lines | −577 (−13.7%) | Dart inventory, physical lines |
| Largest Dart class, dashboard state | 5,146 lines | 5,125 lines | −21 | AST declaration span |
| HiveService Dart class | 4,105 lines | 3,559 lines | −546 | AST declaration span |
| Longest Dart function | 1,392 lines | 1,392 lines | 0 | `showTaskFormDialog`, maximum AST decision count of 209 both ways |
| Hive cloud snapshot apply method | 168 lines | 98 lines | −70 | Same AST declaration boundaries. Payload validation and identity conflict detection moved to `cloud_snapshot.dart` |
| Hive productivity calculation entry point | 187 lines | 19 lines | −168 | Hive selects data and delegates scoring and award rules |
| Dart import edges and cycles | 375 edges, 0 cycles | 401 edges, 0 cycles | +26 edges, 0 cycles | Resolved internal imports, including conditional alternatives. Dart part directives excluded |
| Backend route module | 638 lines | 474 lines | −164 | Physical lines in `backend/main.py` |
| Backend maximum method size | 63 lines | 63 lines | 0 | Radon 6.0.1 span, owner migration |
| Backend maximum cyclomatic complexity | 31 | 31 | 0 | Radon 6.0.1, schedule normalization |
| Backend route module maximum cyclomatic complexity | 31 | 19 | −12 | Radon 6.0.1, responsibility moved to the schedule module |
| Confirmed repeated implementations | Four calendar task editor paths, three period counters, ten string preference reads, two priority-rate paths | One per responsibility | −15 implementations across these four groups | Call-site comparison, existing tests and priority characterization |
| Analyzer errors, warnings and lints | 0 / 0 / 0 | 0 / 0 / 0 | 0 | Flutter analyzer scoped to application, test, integration and inventory sources. Clean-copy rerun passed after addressing two introduced brace-style findings |
| Backend CI lint findings | 0 | 0 | 0 | Pinned Ruff with the workflow selectors |
| Additional Python lint findings | 26 | 26 | 0 | Ruff E4/E7/E9/F/I/UP/BLE/SIM review, outside the existing gate |
| Backend pytest deprecation warnings | 7 | 4 | −3 | Equivalent golden suites, same locks |
| Dart files outside canonical formatting | 6 | 6 | 0 | Same six files under Dart 3.14.2. All changed Dart files pass |
| Confirmed unused runtime dependencies | 0 removals justified | 0 removed | 0 | Direct imports for all 14 non-SDK Flutter runtime dependencies. Platform, generator and Python dependencies reviewed in build, lock and CI configurations |
| Flutter line coverage | 17,624/20,264 (86.97%) | 17,592/20,107 (87.49%) | +0.52 percentage points | Identical line-coverage command. LCOV application source records, excluding generated Dart |
| Production Python statement coverage | 610/684 (89.18%) | 637/711 (89.59%) | +0.41 pp | Coverage.py 7.18.0 with the same lock, MongoDB fixtures and test scope. 74 uncovered statements in both |

The inventory includes source under the application, backend, integration,
tooling and platform directories specified in `tool/ci/code_quality_inventory.dart`.
It counts physical lines including generated source and comments. Dart decision
counts are AST-based comparative indicators. Branches, loops, catches and
short-circuit operators contribute to the count. Radon values are separate
cyclomatic complexity measurements for Python. These measures show where
responsibilities moved and which complex routines are still worth reviewing.

## B. Responsibility matrix

| Component | Previous responsibilities | New responsibilities | Public API preserved | Regression status |
|---|---|---|---|---|
| HiveService | Open and upgrade storage, run local and cloud mutations, score productivity, refresh projections | Own box, locks, live state, pending intents and write order. Delegate schema migration, scoring and cloud validation | Yes | Storage, upgrade and cloud suites pass |
| Hive schema migration | Private functions inside HiveService | Guard schema and date rows, back up source, replay import/move, repair IDs, flush version marker | HiveService initialization preserved | Cold-open, invalid schema, interrupted data and backup cases pass |
| Productivity and routine schedule | One mixed scoring and lookup routine in HiveService | Pure scoring and schedule interpretation. Hive selects occurrences, finds instruction/streak state and persists snapshots | Existing getters and recalculation methods preserved | Mixed phase/task scoring, overnight edges and persisted snapshot pass |
| Cloud snapshot validation | Inlined inside the write transaction | Decode and guard typed remote rows, identities, aliases and revisions before the existing apply path | Existing cloud methods preserved | Revision-aware deletes, conflict replay, partial snapshot and local queue cases pass |
| Calendar UI | Four editor dispatch paths and repeated period counters | Shared editor dispatch and typed counts. Each screen owns its layout and navigation state | Existing screen constructors and UI preserved | Calendar, widget and navigation evidence below |
| FastAPI | Routes, storage startup, MongoDB migration and schedule rules | Lifespan owns database resource, routes coordinate requests, migration and scheduling modules own rules | Generated OpenAPI byte-identical | Real standalone and replica-set suite passes |

## C. Technical debt

| Issue | Technical debt | Severity | Affected files | Recommended fix | Status |
|---|---|---|---|---|---|
| Q1 | Storage and cloud mutation orchestration still require broad service context | Medium | `hive_service.dart`, `cloud_conflict_resolution.dart` | Next isolate session lifecycle and pending intent decoding under existing write queues after interruption/concurrency characterization | Reduced through independently testable boundaries |
| Q2a | FastAPI event decorators and old Starlette 422 constant | Medium | `backend/main.py`, backend tests | Use lifespan and current constant | Resolved for application-owned deprecations |
| Q2b | Motor servicing lifecycle | Medium | `backend/database.py`, lock files | Plan PyMongo Async migration with parity for transactions, cursors, concurrency, startup, error propagation and lock regeneration | Deferred. Lifespan now handles existing client's ownership. [MongoDB migration guide](https://www.mongodb.com/docs/languages/python/pymongo-driver/current/reference/migration/) |
| Q2c | Uvicorn WebSocket legacy transport emits four warnings | Medium | `backend/requirements.txt`, deployment settings | Qualify equivalent queue bounds, incoming-frame size, heartbeat and compression before a transport change | Deferred. Locked SansIO path lacks the configured queue bound used in deploy. [Uvicorn settings](https://uvicorn.dev/settings/) |
| Q2d | Android built-in Kotlin and new DSL compatibility flags | Medium | `android/settings.gradle.kts`, `android/gradle.properties`, voice plugin dependency | Qualify both app and plugin against built-in Kotlin and the new DSL in a dedicated Android update | Deferred. AGP 9.3.1 and Kotlin 2.4.20 locks retained. [Flutter migration guide](https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin) |
| CQ05 | Large Today/dashboard, editor and home build methods | Medium | `dashboard_view.dart`, `quick_add_task_dialog.dart`, `home_views.dart` | Extract tested state or independent subcomponents when touched | Scoped calendar reuse complete. Larger widget state and layout kept intact |
| CQ06 | Legacy positional Hive lists accessed dynamically | Medium | `hive_service.dart`, conflict resolution and serialized model lists | Add typed decoding with fixture coverage for historic row variants | Snapshot boundary typed to `Iterable<Object?>`. Persisted layout retained |
| CQ10 | Task editor allocates controllers before shared Hive reads and its cleanup block | Low | `quick_add_task_dialog.dart` | Put allocations inside the cleanup boundary when qualifying editor setup failures | Existing behavior retained |
| CQ11 | Chrome Flutter test launcher stalls at iframe bootstrap on this workstation | Medium | SDK browser harness, `test/hive_migration_backup_browser_test.dart` | Keep CI browser test and use direct browser probes for local diagnosis | Current Chrome probe passed two process stages |
| CQ11a | Web storage still uses `dart:html` | Medium | IndexedDB backup/restore and web integration helpers | Qualify a separately tested migration to `package:web`, including migration and restore across browser versions | JavaScript Chrome probe passes. Experimental WASM fallback encountered legacy browser APIs. [Dart browser interop](https://dart.dev/interop/js-interop/package-web) |
| CQ13 | Historic formatting allowances and optional Python style debt | Low | `tool/ci/dart-format-baseline.txt`, backend | Prevent new violations with current gates and address existing entries in scoped changes | Existing gates preserved |

Starlette TestClient already uses the locked `httpx2` path at baseline and
emitted zero client-deprecation warnings in both runs. The Android build
emitted built-in Kotlin transition warnings for the app and `record_android`.
The locked recording plugin's 2.x line changes Android build and recording
support, so it warrants dedicated audio/lifecycle validation. [record_android changelog](https://pub.dev/packages/record_android/changelog)

The initial unscoped baseline emitted 1,385 diagnostics while traversing
preexisting archived checkouts under the workspace's ignored `ci-results/`
tree and ancillary files. Zero were in the application, tests and analysis
scope used for comparison. The final analysis ran from an isolated copy of
the current sources to avoid traversing those archives.

## D. Implementation report

| ID | Problem | Change | Maintainability benefit | Risk | Evidence |
|---|---|---|---|---|---|
| CQ-01 | Migration and startup interleaved in the main service | Pass the live box and existing move recovery into the schema migration procedure | One upgrade entry point with its ordering visible | High | Backup-first, legacy identity, nested step, no active-box recreation and retry tests |
| CQ-02 | Time accounting combined Hive access, phase math and award generation | Move deterministic scoring and schedule parsing to storage-free modules | Shared priority and completion interpretation, independent scoring inputs | Medium | Exact time and point totals and serialized reopen, including historical status whitespace |
| CQ-03 | Cloud snapshot validation combined parsing, identities and local writes | Validate first, then apply under the same queue and account barrier | Explicit typed result and authoritative-snapshot guard | High | Matching keys, pending local edits/deletes, cold restart and conflict tests |
| CQ-04 | Calendar views maintained parallel editor dispatch and count rules | Share the editor flow and status counts with selected date and clock supplied by caller | Common task behavior with per-screen state and route contexts | Medium | Deterministic count case and existing calendar/widget suite |
| CQ-05 | Backend lifecycle and domain rules were embedded in routes | Own Motor client in lifespan and extract schedule and legacy migration | App startup and shutdown have one resource owner, route module has fewer domains | High | Full backend suite, lifecycle close/reopen and exact OpenAPI comparison |
| CQ-06 | Quality measurements and error-recovery coverage were difficult to reproduce | Add a repeatable Git revision/working tree inventory and run the backend failure suite in both existing workflow jobs | Reviewable metrics and broader regression protection | Low | Workflow validation, pinned lint and test runs |

An AST comparison found all 124 public `HiveService` constructor, field,
method and accessor signatures identical to the baseline. The backend
lifecycle now closes the owned client on startup failure and on shutdown.
This is the intentional cleanup change. Schema migration and synthetic
upgrades retain the existing version and adapters. Calendar changes preserve
the same actions, caller context, layouts, palette wallpapers and Today tint.
[FastAPI lifespan documentation](https://fastapi.tiangolo.com/advanced/events/)

## E. Changed files

| File | Modification and reason | Compatibility impact |
|---|---|---|
| `lib/services/hive_service.dart` | Delegate schema, score and snapshot parsing. Read string settings through one helper | Existing methods, keys, write order and box listenables retained |
| `lib/services/hive_schema_migration.dart` | Centralize existing schema procedure and metadata keys | Same version, backups, write/flush order and alias handling |
| `lib/services/cloud_snapshot.dart`, `lib/services/cloud_conflict_resolution.dart` | Share validated remote row type and isolate snapshot parsing | Same revisions, account checks, decisions and pending-list layout |
| `lib/services/productivity_calculator.dart`, `lib/services/routine_schedule.dart`, `lib/utils/task_time_utils.dart` | Extract scoring, schedule parsing and shared completion interpretation | Same outputs, time window, label text and historical interpretation |
| `lib/screens/calendar_task_editor.dart`, `lib/utils/calendar_task_counts.dart` | Consolidate dispatch and counts | Same editor actions, due-date comparisons and legacy cancellation inclusion |
| `lib/screens/{day,week,month,year}_view.dart`, `lib/screens/dashboard_view.dart` | Use shared calendar flow, status counts and existing recurrence normalizer | Screen settings, routes, keys and backgrounds retained |
| `backend/{main,database,task_schedule,task_owner_migration}.py` | Add lifespan ownership and move schedule/migration logic | Route schema, validation, owner scoping and transaction options preserved |
| `backend/{test_error_recovery,test_security,test_sync,sync_test_support}.py` | Consolidate isolation fixture and verify startup, shutdown and failed startup | Isolated test database setup only |
| `test/{calendar_productivity_widget_test,calendar_task_counts_test,local_data_regression_test}.dart` | Verify status summaries, phase scoring and persisted reload | Synthetic fixtures only |
| `.github/workflows/{checks,production-release}.yml` | Include backend recovery suite in existing pytest jobs | All prior gates retained |
| `tool/ci/code_quality_inventory.dart` | Report repeatable source, AST and import metrics | Uses locked analyzer already resolved by code generation |
| `docs/architecture.md`, `docs/BACKEND_DEPLOYMENT.md`, this report | Update ownership, persistence, setup and verification documentation | Documentation only |
| `docs/phase07-evidence/synthetic-{direct-offline,consecutive}.json` | Retain generated upgrade receipts for the working tree | Disposable package and synthetic records only |

## F. Test execution and development workflow

| Test suite | Total | Passed | Failed | Skipped | Evidence |
|---|---:|---:|---:|---:|---|
| Flutter host baseline | 406 | 405 | 0 | 1 | `flutter-test-before.log` |
| Storage characterization before code change | 81 | 81 | 0 | 0 | `storage-characterization-before.log` |
| Focused storage, cloud and appearance after | 86 | 86 | 0 | 0 | `storage-characterization-after.log` |
| Focused calendar after | 8 | 8 | 0 | 0 | Calendar summary and count tests, including the new deterministic status case |
| Flutter host after, CI coverage configuration | 408 | 407 | 0 | 1 | `flutter-test-ci-after.jsonl`. Application coverage 87.49% line and 74.03% branch, meeting 85% and 72% floors. Magic Todo coverage floors also passed |
| Flutter host after, baseline line-coverage configuration | 408 | 407 | 0 | 1 | `flutter-test-after.log` and `coverage-after.info`. Repeated after the final lint edits |
| Windows native offline voice opt-in | 1 | 1 | 0 | 0 | Cached locked native library decoded a synthetic local PCM sample. The same case is opt-in and skipped in the default host suite |
| Backend before, real MongoDB | 59 | 59 | 0 | 0 | JUnit and 14 passing subtests |
| Backend after, real MongoDB | 60 | 60 | 0 | 0 | JUnit and 14 passing subtests |
| Release, tooling, signing and coverage guard pytest baseline | 46 | 43 | 0 | 3 | 33 passing subtests. Local preflight dependencies determine skips |
| Bash, PowerShell and workflow validation | 8 Bash files, 3 PowerShell suites | All | 0 | 0 | Bash syntax, script suites, actionlint and pinned workflow paths |
| Dependency and defensive static checks | 2 Python locks, Dart/web, Gradle, native and history scans | All executed checks | 0 | 0 | pip-audit, OSV, Bandit and Gitleaks. The queried pinned dependencies returned no advisories |
| Browser IndexedDB standalone | 2 stages | 2 | 0 | 0 | Separate Chrome processes. Corrupt snapshot detection, safe retry, lost database guard and restore |
| Flutter Chrome harness | 0 executed | 0 | 0 | 0 | Baseline and current attempts both hit the CanvasKit/iframe bootstrap timeout before test assertions. See the separately executed IndexedDB probe |
| Hive adapter regeneration | 1 generated adapter | 1 | 0 | 0 | Clean temporary snapshot. TaskStep adapter matches tracked source after line-ending normalization. The handwritten Task adapter is unchanged in Git |
| Windows release | 1 attempt | 0 | 1 | 0 | Precompile blocker, missing Visual Studio Desktop development with C++. [Flutter setup](https://docs.flutter.dev/platform-integration/windows/setup) |
| Web JavaScript release | 1 | 1 | 0 | 0 | Release with local web resources and optional Wasm preflight disabled |
| Browser release startup and persistence | 2 scenarios | 2 | 0 | 0 | The standard smoke passed on retry with its original navigation, first-frame and console-error checks. First frame in 4,843 ms. A separate disposable Chrome profile reopened the same task after restart |
| Android safe integration | 8 | 8 | 0 | 0 | Journey 1/1, Magic Todo 2/2, secure credentials 1/1 and voice commands 4/4 on the disposable API 37 AVD. Standard DDS harness, each suite exit 0. `android-matched-integration-summary.log` |
| Conditional Android microphone lifecycle | 0 executed | 0 | 0 | 0 | Local headless AVD had audio disabled and lacked the CI synthetic microphone source |
| Windows native Magic Todo integration | 0 executed | 0 | 0 | 0 | The CI path builds the Windows runner and GGUF bridge with Visual Studio's C++ toolchain |
| Synthetic direct-offline APK upgrade | 1 scenario | 1 | 0 | 0 | In-place 101 → 103, schema 4 → 5, 1,501 tasks, matching record counts and content hashes, and verified secure credential on all four launches. [Receipt](evidence/phase-07/synthetic-direct-offline.json) |
| Synthetic consecutive APK upgrade | 1 scenario | 1 | 0 | 0 | Original runner. In-place 101 → 102 → 103, schema 4 → 5, expected incompatible-signer rejection and matching hashes, counts and secure credential on all eight launches. [Receipt](evidence/phase-07/synthetic-consecutive.json) |

Local run logs and coverage artifacts are under
`%TEMP%/momentum-phase07-evidence/`. Backend JUnit and coverage files are under
`%TEMP%/momentum-phase07-backend-*.xml` and
`%TEMP%/momentum-phase07-python-*-coverage.json`. These artifacts are local
validation output.

The API 37 direct-offline guest intermittently lost its phone service during
airplane-mode activation. Two earlier runs stopped at that emulator command.
The passing run used a temporary harness with bounded retries for the observed
phone errors. Mobile-data disable succeeded and both original no-default-network
assertions passed. The repository release gate retains its original script.

The first Journey attempt timed out under emulator load. A saved-APK replay
encountered an Android `DeadSystemException` creating the native surface.
Additional diagnostics exposed a driver extension mismatch when reusing the
test-built APK with `flutter drive`, and a golden comparator stream error with
DDS disabled after a successful scenario. The source-built rerun with DDS
enabled passed both the scenario and harness.

The CI coverage run recorded 94 of 99 application source files in LCOV.
Five sources, including the dashboard and browser-specific storage adapter,
had no instrumented records in that run. Counts and percentages describe
the measured source set. The matching baseline and final line-only runs
instrumented 87 and 93 non-generated application source files respectively.

For local Flutter work, install the SDK version pinned by `checks.yml`, then
run `flutter pub get --enforce-lockfile`. Start with
`flutter test --no-pub` and the affected suite when iterating. Use the CI
command with both `--coverage` and `--branch-coverage` for coverage thresholds.
Run the existing adapter regeneration, formatter allowance and workflow checks
from [CI documentation](../../development/ci.md). Inventory the working tree with
`dart run tool/ci/code_quality_inventory.dart`. Pass the baseline SHA as the
last argument to measure the same scope from Git without switching branches.

For backend work, use Python 3.12 and install both hashed requirement files into
an isolated environment. Run `python -m pip check`. Use standalone and replica
set test databases for the integration command from `checks.yml`. The lifecycle
tests use injected collections and the database suites use disposable database
names. See the backend deployment guide (archived on `feature/future-backend`).

Use per-test Hive directories and awaited cleanup for storage tests. Widget
tests should wait on observable UI or durable write outcomes. View state owns
its controllers and subscriptions. Transport and native recording/inference
objects should be closed by their existing owning service, with timeouts and
cancellation preserved. The architecture overview documents ownership across
the client and backend. [Architecture](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/blob/30d1638658013da0a8d8e6ff1f3c1bce5135494a/docs/architecture.md#current-system-and-boundaries)

The lifecycle review traced controller and focus disposal in the Calendar,
Journal, Journey and Magic Todo views. MainScreen removes the reminder
observer and cancels its timer. Magic Focus cancels its timer on teardown.
The sync transport cancels socket subscriptions, heartbeat and pong timers.
Voice capture cancels its input subscription and disposes the recorder and
notifiers. The native inference bridge frees FFI allocations in a `finally`
block and uses scoped C++ ownership for the model, context and sampler.

## G. Previous phase protection

| Area | Previous verified rating or assessment | Current verified rating | Regression evidence |
|---|---|---|---|
| Data integrity | 8/10 local assessment in [Phase 01](phase-01-data-integrity.md) | No new numerical rating | Storage, cloud revision, migration transaction and IndexedDB suites passed |
| Security | 8/10 repository assessment in [Phase 02](phase-02-security.md) | No new numerical rating | Authentication, owner isolation, secret scan, dependency checks and release guards exercised locally |
| Backward compatibility | [Phase 04](phase-04-functional-correctness.md) cited 7/10. The Phase 03 target remained unverified | No new numerical rating | Hive adapters, package ID and signed release gates retained. Historical signed APK and production signer verification remain open |
| Functional correctness | 7/10 local assessment in [Phase 02](phase-02-security.md). The Phase 04 target remained unverified | No new numerical rating | Date, task, period, schedule, and scoring regression evidence in Section F |
| Error handling | [Phase 05](phase-05-error-handling.md) recorded the brief's 6/10 baseline and an unverified 8.5+/10 target | No new numerical rating | Tested rollback/retry cases and client cleanup on startup failure |
| Feature completeness | [Phase 06](phase-06-feature-completeness.md) recorded the brief's 7/10 baseline and withheld a new rating | No new numerical rating | Host and device results in Section F, including prior Phase 06 fixtures |

## H. Evaluation and PR summary

| Area | Previous rating | Target | Verified new rating | Reason |
|---|---:|---:|---|---|
| Code quality | 7/10 | 8.5+/10 | Withheld | The measured improvements and local checks support review. Required platform and compatibility qualification still has open gates |

The PR separates schema upgrade, productivity calculations and cloud payload
validation from the Hive orchestrator. It consolidates four calendar editor
paths, adds FastAPI lifespan ownership, moves two backend domains out of the
route module and adds startup/recovery coverage to CI. The branch is ready for
code review. Require green Windows release and standard Flutter Chrome jobs
before merging. Production signing continuity and historical APK upgrade
qualification remain release gates.
