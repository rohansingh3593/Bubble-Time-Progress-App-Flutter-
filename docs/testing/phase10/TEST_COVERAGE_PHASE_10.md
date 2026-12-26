# Phase 10 test coverage

The implementation branch is `feature/test_coverage_1`. The pre-change baseline is `d95a18660ed77ce623d437a7ffb669c42bb7d762`, which matched the fetched `develop` ref. The baseline used the existing suites and freshly captured reports. The earlier local coverage assessment is available for historical context. [Previous coverage report](../../archive/audits/flutter-and-sync-qa.md)

## Review summary

- Prioritize persisted records, revision guards, transactional rollback, account boundaries and recovery retries. The focused tests assert final state, including record identity and retained fields. [Requirements and test cases](REQUIREMENTS_TRACEABILITY.md)
- CI validates Flutter machine output and backend JUnit for missing results, failures and unexpected skips. The host allows the one explicitly opt-in speech fixture. Separate native execution supplies actual speech evidence. The Android release workflow calls repository checks and the synthetic upgrade matrix before the protected release job can proceed. The existing signing and candidate-specific historical upgrade requirements still apply.
- The local Windows SDK is Flutter 3.50.2/Dart 3.14.2. CI pins Flutter 3.50.3. Coverage comparisons use the same local instrumentation on both sides. [Coverage and instrumentation](COVERAGE_COMPARISON.md)
- The final host run passed 437 Flutter cases with one expected native-speech skip. The separate opt-in Windows native speech run passed. The backend and tooling run passed 150 cases and 75 subtests with zero skips. The live Flutter-to-FastAPI sync scenario, isolated Android Journey and direct Chrome IndexedDB recovery all passed. [Test execution](TEST_EXECUTION_REPORT.md)

## Changed files

| File | Test improvement | Coverage benefit | Regression risk |
| --- | --- | --- | --- |
| `backend/test_sync.py` | Exercise competing inserts, guarded concurrent updates and transaction retries | REST, sockets, standalone and replica-set state | Synthetic database interactions |
| `backend/test_error_recovery.py`, `backend/test_security.py` | Exercise boundary, failure and cleanup contracts | Request and connection handling | Synthetic credentials and inputs |
| `test/attachment_recovery_test.dart`, `test/hive_upgrade_regression_test.dart`, `test/recovery_import_regression_test.dart` | Assert exact bytes and recorded identities across corrupt, invalid and competing recovery attempts | High-risk persistence and restart behavior | Synthetic fixtures with fault injection |
| `test/cloud_snapshot_regression_test.dart`, `test/cloud_sync_test.dart` | Check stable identities and verify offline review, rejected merge, retry and two-client convergence | Snapshot and widget conflict resolution | Loopback fixture server |
| `test/phase09_settings_test.dart`, `test/support/hive_widget_interaction.dart`, `test/support/journey_persistence_scenario.dart` | Verify keyboard traversal at 200% text and a task's complete lifecycle through Hive reopen | Accessibility, calendar movement and linked milestones | Shared host and device test harness |
| `tool/ci/web/indexeddb_recovery.dart`, `tool/ci/web/indexeddb_recovery.py` | Compile and exercise recovery in Chrome with a disposable profile | Verified backup, nested task restore and missing-active guard | Local, synthetic IndexedDB only |
| `tool/ci/live_sync.py`, `tool/ci/live_sync_test.dart` | Start a real FastAPI server with disposable MongoDB and drive two Flutter Hive clients through offline conflict and merge | Authenticated HTTP/WebSocket and durable convergence across both clients and server | Loopback-only server and unique synthetic database |
| `backend/.coveragerc`, `backend/requirements-ci.in`, `backend/requirements-ci.txt` | Pin branch instrumentation and define the deployed backend scope | Reproducible backend line and branch denominators | CI dependency and reporting only |
| `tool/ci/check_test_results.py`, `tool/ci/test_test_results.py` | Validate machine results, terminal outcomes and exact skip exceptions | CI result integrity | Mandatory gates can expose previously silent skips |
| `.github/workflows/checks.yml`, `.github/workflows/production-release.yml`, `.github/workflows/android-upgrade-qa.yml`, `tool/ci/check_scope.py` | Add result gates, archive reports and require candidate checks | Hosted and release regression coverage | Additional mandatory jobs and artifacts |

## Previous phase protection

| Evaluation area | Latest prior assessment | Phase 10 reassessment | Regression evidence |
| --- | --- | --- | --- |
| Data integrity | 8/10 local | No new rating | Hive and MongoDB persisted-record assertions. [Phase 01](../../archive/audits/phase-01-data-integrity.md) |
| Security | 8/10 repository | No new rating | Synthetic account and release-policy regressions. [Phase 02](../../archive/audits/phase-02-security.md) |
| Backward compatibility | Production qualification open | No new rating | Historical Hive, synthetic upgrade and production APK qualification retain separate evidence. [Phase 03](../../archive/audits/phase-03-backward-compatibility.md) |
| Functional correctness | 7/10 local in the Phase 02 assessment | No new rating | Existing calendar, task and productivity suites. [Phase 04](../../archive/audits/phase-04-functional-correctness.md) |
| Error handling | 6/10 starting assessment | No new rating | Existing and added fault-injection assertions. [Phase 05](../../archive/audits/phase-05-error-handling.md) |
| Feature completeness | 7/10 starting assessment | No new rating | Existing feature suites and journey evidence. [Phase 06](../../archive/audits/phase-06-feature-completeness.md) |
| Code quality | Release-wide score unverified | No new rating | Format, analysis and workflow checks. [Phase 07](../../archive/audits/phase-07-code-quality.md) |
| Performance | Bounded benchmark results | No new rating | Existing synthetic workload harness. [Phase 08](../../performance/phase08/README.md) |
| UI/UX | 8.23/10 sampled heuristic | No new rating | Appearance, wallpaper and interaction regressions. [Phase 09](../../ui_ux/phase09/UI_UX_PHASE_09.md) |

## Assessment

| Evaluation area | Supplied prior rating | Target | Verified new rating | Reason |
| --- | --- | --- | --- | --- |
| Test coverage | 8/10 | 9.5+/10 | Withheld | Coverage and platform acceptance gaps remain. [Remaining gaps](REMAINING_TEST_GAPS.md) |

Review this change as a test-coverage increment. Keep Phase 10 acceptance open until the listed platform and coverage gaps have reproducible evidence. [Test execution](TEST_EXECUTION_REPORT.md)
