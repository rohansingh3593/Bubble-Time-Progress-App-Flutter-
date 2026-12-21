# Phase 10 coverage comparison

The baseline is fetched `develop` at `d95a18660ed77ce623d437a7ffb669c42bb7d762`. Flutter percentages use emitted LCOV records under `lib/` on Flutter 3.50.2. Backend percentages use executable statements and branch destinations reported by coverage.py 7.13.1 for deployed modules.

| Coverage area | Before | After | Target | Improvement | Status |
| --- | ---: | ---: | ---: | ---: | --- |
| Flutter application lines | 17,820/20,327 (87.67%) | 17,870/20,328 (87.91%) | ≥95% | +0.24 pp | Below target |
| Flutter application branches | 4,737/6,374 (74.32%) | 4,771/6,375 (74.84%) | ≥90% | +0.52 pp | Below target |
| Magic Todo scoped lines | 370/373 (99.20%) | 370/373 (99.20%) | 100% | 0.00 pp | Floor met |
| Magic Todo scoped branches | 127/130 (97.69%) | 127/130 (97.69%) | 100% | 0.00 pp | Floor met |
| Backend lines | 639/713 (89.62%) | 682/713 (95.65%) | ≥95% | +6.03 pp | Met locally |
| Backend branches | 199/230 (86.52%) | 212/230 (92.17%) | ≥90% | +5.65 pp | Met locally |

The Windows host job raises the application floors to 87% line and 74% branch. Linux candidate staging checks the former repository application floors, and the candidate must also pass the Windows host job. CI retains the Magic Todo floors of 366/369 lines and 126/129 branches. Backend CI enforces 94% lines and 91% branches, leaving margin for the pinned hosted environment. Percentage-point deltas use the underlying counts.

## Flutter files with changed coverage

| File | Lines before | Lines after | Branches before | Branches after | Branches still uncovered |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `lib/screens/cloud_conflicts_screen.dart` | 112/162 | 151/163 | 27/61 | 48/62 | 14 |
| `lib/screens/home_views.dart` | 548/588 | 552/588 | 130/166 | 133/166 | 33 |
| `lib/screens/journey_timeline_view.dart` | 398/436 | 398/436 | 102/123 | 103/123 | 20 |
| `lib/services/cloud_conflict_resolution.dart` | 190/197 | 193/197 | 62/72 | 63/72 | 9 |
| `lib/services/cloud_snapshot.dart` | 42/45 | 45/45 | 18/22 | 21/22 | 1 |
| `lib/services/durable_image_store.dart` | 103/106 | 103/106 | 50/54 | 51/54 | 3 |
| `lib/services/hive_service.dart` | 1,869/2,002 | 1,869/2,002 | 700/819 | 701/819 | 118 |
| `lib/services/recovery_import_journal.dart` | 35/35 | 35/35 | 11/15 | 13/15 | 2 |
| `lib/services/recovery_import_service.dart` | 115/117 | 116/117 | 42/47 | 43/47 | 4 |

Both runs instrumented the same 95 library files. The expanded conflict test caused the runtime to emit one additional line and branch record in `cloud_conflicts_screen.dart`. The full per-file counts and raw branch records are in the `flutter-coverage.json` and `flutter.lcov` files under the `baseline` and `final` artifact directories.

At the final denominator, the Flutter targets would require at least 1,442 additional covered lines and 967 additional covered branches. Large branch gaps include the task editor (147), Streak (126), dashboard appearance (118), Hive storage (118), Magic Todo screen interactions (83), productivity timeline (76) and offline speech service (48). Prioritize Hive recovery and task edits by data-loss risk before branches that only change presentation.

## Backend file coverage

Each cell is covered items over instrumented items. A dash indicates zero branches. The exact missing statements and branch destinations, with method and class aggregates, are in `coverage/phase10/baseline/backend-production-coverage.json` and `coverage/phase10/backend-final/backend-coverage.json`.

| File | Lines before | Lines after | Branches before | Branches after | Remaining gap |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `backend/check_mongo.py` | 0/28 | 22/28 | 0/4 | 1/4 | Diagnostic command process entry and exits |
| `backend/database.py` | 12/12 | 12/12 | — | — | — |
| `backend/main.py` | 270/292 | 288/292 | 73/82 | 81/82 | Residual API/socket error paths |
| `backend/models.py` | 31/31 | 31/31 | — | — | — |
| `backend/request_errors.py` | 49/52 | 49/52 | 11/14 | 11/14 | Remaining exception mapping branches |
| `backend/security.py` | 98/106 | 98/106 | 33/36 | 33/36 | Remaining token and production policy branches |
| `backend/task_owner_migration.py` | 46/52 | 47/52 | 16/20 | 17/20 | Remaining transactional migration errors |
| `backend/task_schedule.py` | 86/89 | 86/89 | 55/60 | 55/60 | Residual schedule normalization branches |
| `backend/websocket_manager.py` | 47/51 | 49/51 | 11/14 | 14/14 | Two remaining executable lines |

## Instrumentation and exclusions

The Flutter baseline instrumented 95 of 100 Dart library files. Each instrumented file emitted branch records. The five omitted files are `lib/constants/colors.dart`, `lib/screens/dashboard_view.dart`, `lib/services/hive_indexed_db_web.dart`, `lib/services/magic_local_model.dart` and `lib/services/sync_socket.dart`. These include compile-time constants, a legacy screen, a browser-only implementation and conditional-export facades. Generated Hive adapters remain in scope wherever the test compiler instruments them. Emitted line and branch records enumerate hits and misses by source line. The Flutter LCOV did not supply class and function aggregates.

The backend report excludes pytest modules and `backend/sync_test_support.py`. All nine deployed Python files are present, including the previously unexecuted `check_mongo.py`. The baseline instrumented test modules, so its production-only export applies the deployed-source filter to the saved data.

Dart host LCOV lacks measurements of browser-only IndexedDB code, Kotlin, C++, native plugins, the inference library and production release artifacts. Actual platform runs have separate evidence. [Platform matrix](REMAINING_TEST_GAPS.md)
