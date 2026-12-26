# Flutter and sync QA report

> Historical reference. Backend procedures and cloud-sync results describe the
> code preserved on `feature/future-backend`. See [current architecture](../../architecture.md)
> and [repository checks](../../development/ci.md) for the local-only branch.

## Scope and evidence

Application coverage was measured by the Windows host suite on Flutter 3.50.2, using all emitted line and branch records under `lib/`. GitHub Actions pins Flutter 3.50.3. The six-file Magic Todo business-logic scope uses the same LCOV. Backend tests and device runs have separate evidence. No coverage exclusions were changed.

## Measured coverage

| Host run | Application lines | Application branches | Magic Todo lines | Magic Todo branches |
| --- | ---: | ---: | ---: | ---: |
| Reproduced baseline | 9,905 / 18,505 (53.53%) | 2,534 / 5,549 (45.67%) | 366 / 369 (99.19%) | 126 / 129 (97.67%) |
| Storage, sync and first widget tranche | 14,327 / 18,563 (77.18%) | 3,607 / 5,597 (64.45%) | 366 / 369 (99.19%) | 126 / 129 (97.67%) |
| Calendar, task editor, appearance and Magic Todo tranche | 15,403 / 18,553 (83.02%) | 3,934 / 5,598 (70.28%) | 366 / 369 (99.19%) | 126 / 129 (97.67%) |
| Final host suite | **15,969 / 18,549 (86.09%)** | **4,072 / 5,598 (72.74%)** | **366 / 369 (99.19%)** | **126 / 129 (97.67%)** |

The original request quoted 45.72% branch coverage. The local baseline emitted 45.67%, which the report uses for before-and-after comparisons. Line coverage increased by 32.56 percentage points and branch coverage increased by 27.07 percentage points.

The application passes the new CI floors of 85% line and 72% branch. The 85% line target passed. The 80% branch target failed by 7.26 percentage points and would require 407 additional branch hits with the measured denominator of 5,598. The [CI workflow](../../development/ci.md) retains a separate gate for the six-file Magic Todo scope.

### Instrumentation inventory

| File omitted from the host LCOV | Reason |
| --- | --- |
| `lib/constants/colors.dart` | Compile-time color constants |
| `lib/screens/dashboard_view.dart` | Legacy dashboard with no active app route or test importing it |
| `lib/services/magic_local_model.dart` | Conditional export facade that selects a platform implementation |

The baseline also omitted `lib/recovery_main.dart` and `lib/services/magic_local_model_unsupported.dart`. Recovery widget coverage and a host test of the unsupported implementation now instrument both. The unsupported implementation test imports it directly in the VM. A browser execution remains separate device or platform evidence.

## Execution results

| Run | Result | Evidence |
| --- | --- | --- |
| Baseline Flutter host suite | 188 passed and one opt-in native speech test skipped | `ci-results/flutter-qa-baseline.jsonl`, `coverage/qa-baseline.lcov.info`, `coverage/qa-baseline.json` |
| First expanded Flutter host suite | 292 passed and one skipped | `ci-results/flutter-qa-milestone-1.jsonl`, `coverage/qa-milestone-1.json` |
| Second expanded Flutter host suite | 308 passed and one skipped | `ci-results/flutter-qa-milestone-2.jsonl`, `coverage/qa-milestone-2.json` |
| Final Flutter host suite | 314 passed, one skipped, zero failures | `ci-results/flutter-qa-final.jsonl`, `coverage/qa-final.lcov.info`, `coverage/qa-final.json` |
| Coverage gates | CI floors passed. The requested target check returned exit code 1 for application branch coverage. | `ci-results/qa-coverage-gates.log`, `ci-results/qa-coverage-target.log`, `coverage/qa-target.json` |
| Backend, recovery tooling and coverage checker | 30 tests and 14 subtests passed, including the real MongoDB REST and WebSocket scenario on a disposable loopback MongoDB 8.0.40 instance | `ci-results/backend-qa.xml` |
| Android API 37 emulator | One safe-flavor Journey integration test passed against the final source | `ci-results/android-journey-qa.log` |
| Physical devices | Hardware procedures recorded and pending execution | [Physical-device procedures](../../development/physical-device-qa.md) |
| Static checks | Dart analysis, formatting against the existing baseline, workflow path validation, Android script syntax, and diff whitespace checks passed | Local checks on the final workspace |

Early host attempts caught rendering and controller-lifetime failures, listed below, and timeouts in test fixtures that observed Hive rows before their writes and derived-data refreshes completed. The verified cases wait for write completion or a terminal UI state. The host suite retains its existing opt-in native speech test.

## Test inventory

| Suite | Regression coverage |
| --- | --- |
| `test/local_data_regression_test.dart` | Hive schema validation, failed backup and retry, partially applied reward funding, interrupted journal writes, instruction cadences and awards, routine isolation, leap days, overnight completion, concurrent withdrawals, persisted profile and preferences |
| `test/recovery_import_regression_test.dart` | Reviewed import validation, conflict and duplicate archive handling, leap-day restoration, rollback after a failed flush and successful retry |
| `test/instruction_model_regression_test.dart`, `test/instruction_storage_test.dart`, `test/instruction_recurrence_test.dart` | Legacy option records, linked-task and phase data, media compatibility, selection boundaries, and weekly, monthly, and yearly rollovers |
| `test/api_client_boundary_test.dart`, `test/cloud_sync_test.dart` | REST response validation, redacted error reporting, request encoding and revisions, snapshot authority, account changes, throttling, concurrent local edits, and idempotent offline delete replay |
| `test/instruction_dashboard_test.dart`, `test/goal_dashboard_test.dart` | Linked phases, replacing a followed result with Missed, instruction sheet scrolling, disable and archive persistence, invalid and stale goal edits, deadline and status history, available budget and exact funding |
| `test/productivity_and_streak_widget_test.dart` | Progress date ranges and persisted point details, period counts, reward validation and cancel, habit completion and notes, Day schedule resizing and metrics, and committed instruction awards for completed and missed occurrences |
| `test/calendar_productivity_widget_test.dart` | Week selection and Day navigation across the year boundary, leap-month totals including recorded phase time, and yearly rankings that exclude next-year activity |
| `test/progress_profile_widget_test.dart`, `test/streak_profile_widget_test.dart` | Photo preview and archive retention, avatar fallback, persisted milestones and rank, username editing and cancellation, and navigation to Journal and Journey |
| `test/task_editor_regression_test.dart` | Linked instruction drafts remain local during a task-save failure, retry uses the final task name, discard preserves stored data, new categories and delegates save with the task, and overnight routine bonus editing preserves identity |
| `test/log_earn_batch_test.dart` | Batch completion stops on a canceled review, retains earlier completions, excludes canceled tasks, and retries instruction review without losing selections |
| `test/motivation_motto_dashboard_test.dart` | Motto validation, ordering, enablement, save and undo retries, disk reload, and reminder preferences |
| `test/journal_recovery_widget_test.dart`, `test/recovery_screen_test.dart` | Draft and reflection retry, date-navigation protection, journal delete and undo, reviewed archive cancellation and duplicate detection, persistence when refresh fails |
| `test/appearance_preferences_test.dart`, `test/voice_recording_level_test.dart` | Exact palette wallpaper mapping and foreground contrast, appearance preferences across restarts, silent and short recordings, and microphone permission and start/stop handling |
| `test/magic_local_model_unsupported_test.dart`, `test/magic_saved_checklist_widget_test.dart` | Browser fallback contract exercised on the host, persisted checklist completion and recovery, and saved Focus session handling |
| `test/journey_persistence_test.dart`, `integration_test/journey_persistence_test.dart` | Create a task through the app, find Journey through feature search, validate and save a linked milestone, delete and undo it, then reopen Hive and verify persistence through app routes |
| `test/journey_timeline_history_test.dart` | Newest-first daily history, generated summaries and linked manual activity, missing attachment handling, and manual-entry removal controls |
| `backend/test_sync.py` | Verified sync session ownership, calendar and payload boundaries, compare-and-swap retry and exhaustion, owner-scoped delete, migration collision reporting, WebSocket authentication and cleanup. The existing live MongoDB scenario covers durable REST and WebSocket behavior. |
| `tool/ci/test_coverage.py` | Valid and malformed LCOV, duplicate source records, exact scoped floors, whole-app floors, and inventory of files missing instrumentation |
| [Physical-device procedures](../../development/physical-device-qa.md) | Upgrade, recovery, offline sync, recording permissions and interruptions, accessibility, and wallpaper behavior |

## Defects exercised by the new regressions

- Day occurrence instructions could retain a staged selection and grant its points after the user switched the task to Missed. The save path now applies selections only to completed occurrences.
- The linked-instruction decoration could obscure checkbox feedback. The checkboxes now paint feedback on a Material surface above the decoration.
- Closing a dialog could dispose a text controller while the field was still mounted. The task editor now waits for route removal. Reward, taxonomy, instruction, username, and habit note fields keep their text state with the widget.
- The instruction action sheet could overflow when its actions did not fit the viewport. The sheet now allows vertical scrolling.
- A habit detail row could clip long values on narrow screens. The value now wraps within its share of the available width.
- A task-save failure could leave the new task’s instructions in storage. The editor retains drafts until the task write succeeds, then saves the instructions under the final task name.
- A long linked-task label could overflow a Journey chip. The chip now wraps the label within the width of its card.

## Remaining gaps

- The largest measured branch gaps include the task editor (140 misses), Streak (124), dashboard themes (118), Hive storage (111), Magic Todo screen interactions (88), and Progress (76). The per-source report gives counts for every instrumented Dart file.
- Physical-device audio and permission interruptions, crash or power-loss recovery during Hive writes, browser IndexedDB backup, and simultaneous sync with two physical devices remain pending. Automated storage failures use isolated fixtures and loopback services. The Android integration run used an emulator.
- The GitHub Actions thresholds were exercised against local Flutter 3.50.2 output. A hosted run on the workflow's pinned Flutter 3.50.3 is pending.

## Reproduction

```sh
flutter test --no-pub --concurrency=2 --coverage --branch-coverage --coverage-path=coverage/qa-final.lcov.info --machine
python tool/check_magic_todo_coverage.py coverage/qa-final.lcov.info --minimum-app-line 85 --minimum-app-branch 72 --json coverage/qa-final.json
python tool/check_magic_todo_coverage.py coverage/qa-final.lcov.info --minimum-app-line 85 --minimum-app-branch 80 --json coverage/qa-target.json
python -m pytest -q backend/test_sync.py tools/data_recovery/test_recover.py tool/ci/test_coverage.py --junitxml=ci-results/backend-qa.xml
flutter test --no-pub -d <android-serial> --flavor safe integration_test/journey_persistence_test.dart
```

Use the hash-locked backend requirements for the test command. Set `MOMENTUM_TEST_MONGO=1` and `MOMENTUM_TEST_MONGO_PORT` when running a disposable loopback MongoDB instance. See [CI](../../development/ci.md) for workflow artifacts and gate configuration.
