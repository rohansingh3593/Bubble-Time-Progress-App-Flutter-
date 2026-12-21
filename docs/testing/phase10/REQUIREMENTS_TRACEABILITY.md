# Phase 10 requirements traceability

The status reflects evidence from this branch. The exact suites, inventories and raw result locations are in the [execution report](TEST_EXECUTION_REPORT.md). Coverage metrics are in the [coverage comparison](COVERAGE_COMPARISON.md).

| ID | Requirement | Unit and service | Widget | Integration and E2E | Status |
| --- | --- | --- | --- | --- | --- |
| TC01 | Current baseline | Flutter and Python results and coverage | Host run | Disposable MongoDB, browser and Windows attempts | Measured with platform limitations |
| TC02 | Risk-based analysis | Prioritize identity, revision guards, data loss and recovery | Review unsaved errors and conflict review | Inspect omitted and undercovered source | Partial |
| TC03 | Dart business rules | Existing calendar, recurrence, rankings, streaks, reward, focus and task suites | — | Hive reload fixtures | Partial |
| TC04 | Active feature interactions | — | Existing Today, period, editor, journal, rewards, instruction, settings and voice suites | Shared host/device stories | Partial |
| TC05 | Critical branches | Replay, recovery, authorization and failure contracts | Conflict interaction | Transaction failure and retry | Partial |
| TC06 | Data integrity | Hive and recovery safeguards | Review and confirm recovery | MongoDB rollback and exact record checks | Expanded |
| TC07 | Compatibility | Hive fixtures and release tooling | — | Real browser recovery, both synthetic Android upgrade sequences and wrong-signer rejection | Partial, historical gate open |
| TC08 | REST contracts | Validation, errors, guarded mutations and retry | — | Real standalone storage | Expanded |
| TC09 | MongoDB | Database initialization and index contracts | — | Real standalone and replica-set rollback | Expanded |
| TC10 | WebSocket and sync | Notification cleanup and replay | Conflict review and durable state | Two Flutter Hive clients, FastAPI HTTP/WebSockets and persisted MongoDB | Expanded, device parity open |
| TC11 | Security regressions | Owner access, token rules, safe errors, Android policy | — | Socket isolation and signing tooling | Partial |
| TC12 | Fault injection | Failed persistence, attachment checks and backend faults | Error feedback and retry | MongoDB rollback | Expanded |
| TC13 | Magic Todo | Existing fallback and output validation | Existing checklist and Focus journeys | Real Android standalone GGUF inference and hosted Flutter bridge job | Partial, Flutter bridge pending |
| TC14 | Speech and commands | Existing command grammar and permission/lifecycle fixtures | Existing typed voice workflow | Local Windows native model and Android CI suites | Partial |
| TC15 | User journeys | — | Shared test harness and feature suites | Persisted Journey and task lifecycle fixture | Partial |
| TC16 | Platform execution | — | Host suite | Android, Windows and Web jobs | Partial |
| TC17 | Accessibility and visual regression | Existing contrast checks | Existing semantics, keyboard and responsive tests | Phase 09 screenshots | Golden suite open |
| TC18 | Performance | Existing algorithmic and workload assertions | — | Windows workload and browser release harness | Partial |
| TC19 | Test maintainability | Reuse existing fixtures and CI contracts | Reuse storage and sync harnesses | Disposable databases | Improved |
| TC20 | Assertion effectiveness | Focused temporary-copy mutations | — | Mongo-related assertions targeted | Partial |
| TC21 | CI and release gates | Result checker regression tests | Host skip gate | Mandatory candidate checks, artifacts and synthetic upgrade evidence | Implemented, hosted execution pending |
| TC22 | Reporting | Per-file line and branch reports | Host measured scope | Execution, skip, platform and gap reports | Implemented within available evidence |

## Critical scenarios

| Component | Branch or case | Expected behavior | Evidence |
| --- | --- | --- | --- |
| REST task create | Competing insert with the same owner and stable ID | Retry advances the existing revision and preserves one record | `backend/test_sync.py` |
| REST task update | Stale and simultaneous guarded writes | One concurrent winner, durable record and conflict for the stale request | `backend/test_sync.py` |
| MongoDB owner migration | Conflict after a transaction batch boundary | Every original document survives rollback and retry migrates the expected records | `backend/test_sync.py` |
| WebSocket | Concurrent owner clients and reconnect | Only matching subscribers receive the committed revision | `backend/test_sync.py` |
| CI runner | Wrong source for an allowlisted skip, incomplete output, failure or zero passes | Exit nonzero with a specific diagnostic | `tool/ci/test_test_results.py` |

## Added and extended test inventory

The machine reports list individual cases, including parameterized inputs and their outcomes. The inventory below groups cases sharing a fixture and business assertion.

| Test ID | Module and test type | Objective and expected outcome | Actual result | Status |
| --- | --- | --- | --- | --- |
| P10-T01 | Attachment recovery, Flutter service | A corrupt destination stays untouched and the verified retry preserves the original bytes and managed reference | Exact bytes and recovered references matched | Passed locally |
| P10-T02 | Hive startup, Flutter service | Negative and future schema versions preserve the exact files, then a supported marker permits a safe reopen | Both marker cases passed, including reopen | Passed locally |
| P10-T03 | Recovery import, Flutter service | Malformed rows following a valid row leave no partially imported records | Journal and task boxes matched the pre-import fixture | Passed locally |
| P10-T04 | Recovery import, Flutter service | A second reviewed import is rejected while the first is busy, and its later retry cannot duplicate records | Concurrent attempt was rejected and retry was idempotent | Passed locally |
| P10-T05 | Cloud snapshot, Flutter unit | Canonical IDs win in either order. Ambiguous aliases, duplicate keys and bad revisions cannot retire an unrelated task. | Stable IDs and quarantine outcomes matched | Passed locally |
| P10-T06 | Conflict review, Flutter widget | An offline merge is disabled, stale write refreshes review, retry preserves checklist hierarchy and converges | One successful guarded write, exact payload on both clients and cleared pending journal after reopen | Passed locally |
| P10-T07 | Task and Journey, shared widget and device scenario | Capture, edit, complete, reopen, reschedule and reload the same task and its linked milestone | Stable ID, calendar placement and full milestone record matched after reopen | Passed on host and API 37 emulator |
| P10-T08 | More search, Flutter widget | At 200% text and 320 px width, Tab reaches search and clear, the empty result announces a live region and Enter restores the list | Focus order, semantics and visible state matched | Passed locally |
| P10-T09 | FastAPI, MongoDB and WebSocket | Guarded concurrent writes publish only one durable winning revision to matching subscribers | Both allowed subscribers saw the winner and the other owner remained isolated | Passed locally |
| P10-T10 | Owner migration, replica set | A late transaction conflict preserves all legacy documents and a subsequent reviewed retry succeeds | Full document comparisons passed before and after the retry | Passed locally |
| P10-T11 | HTTP validation and retry, backend unit/API | Invalid inputs preserve durable state. A retryable same-identity insert converges. Exhausted retry and deleted readback suppress successful acknowledgement. | Correct response and state checks passed | Passed locally |
| P10-T12 | Socket registry and datastore probe, backend unit/API | Failed handshakes and failed cleanup preserve bounded capacity. Diagnostic responses preserve expected outcome and cleanup. | Capacity, cleanup and status assertions passed | Passed locally |
| P10-T13 | CI results and coverage gate, tooling | Incomplete, empty, failed, skipped and below-floor reports fail with specific diagnostics | Guard tests and actual machine reports passed | Passed locally |
| P10-T14 | IndexedDB recovery, Chrome integration | A verified backup is reusable, complete nested data survives restore/reopen, corruption preserves the source and a missing active database stays absent | All four assertions passed in isolated Chrome | Passed locally |
| P10-T15 | Live sync, Flutter and FastAPI integration | A competing online edit survives, an offline Hive edit survives reopen, a guarded merge reconciles both and notifies the second client | Both reopened clients matched the reviewed payload. The standalone server retained one stable record with the nested checklist. | Passed locally |

## Required user journeys

| Journey | Best evidence in this phase | Remaining acceptance work |
| --- | --- | --- |
| 1. Create, edit, complete and reopen a task | Shared task/Journey scenario on host and Android verifies stable ID and completion bucket | Windows and Web parity |
| 2. Move a task across calendar periods | Shared scenario on host and Android moves the task across a month boundary and reloads it through Plan | Windows and Web parity |
| 3. Create and complete a recurring task | Task and routine history host regressions cover occurrence state and series identity | Full device lifecycle |
| 4. Generate and save a Magic Todo checklist | Host acceptance and saved-checklist suites, plus existing Android integration | Current-commit native and Android acceptance |
| 5. Review and apply a Magic Todo result | Magic Todo host acceptance and contract suites | Real native model review path |
| 6. Start, pause and finish Focus | Focus state and widget cases in the Magic Todo suites | Complete installed-app lifecycle |
| 7. Create, edit and reopen a journal | Host journal recovery suite and Chrome release journal journey | Windows and Android parity |
| 8. Create a Journey milestone | Shared Journey fixture checks creation, linking, undo and complete persisted record | Hosted Windows parity |
| 9. Review updated productivity stats | Host productivity/calendar suite and Chrome weekly-productivity journey | Installed Windows and Android parity |
| 10. Complete a habit and verify a streak | Host productivity and streak widget suites | Device journey |
| 11. Create and fund a goal | `test/goal_dashboard_test.dart` and local funding regressions | Device journey |
| 12. Create and redeem a reward | Host reward and productivity widget suites | Complete device redemption journey |
| 13. Change theme and wallpaper | Host settings and appearance tests and Chrome appearance journey | Installed-app restart and assistive technology |
| 14. Edit offline and sync on reconnection | Fixture tests check bounded replay. The live host scenario verifies the offline edit survives client reopen and reconnect. | Device and browser parity |
| 15. Resolve a sync conflict | Confirm and retry via widget tests. Two live Flutter clients, FastAPI and MongoDB verify guarded merge and durable convergence. | Physical-device and deployed-service parity |
| 16. Recover after interrupted persistence | Recovery import journal, Hive interruption and browser backup fixtures | Process termination and storage exhaustion on devices |
| 17. Restart and verify existing data | Hive reopen for Journey and task on host and Android, host conflict reopen and Chrome browser storage reopen | Installed Windows and Android process-restart matrix |
| 18. Upgrade an isolated app and verify data | Host historical Hive adapters, offline A → C and consecutive A → B → C with full record comparisons | Interrupted-upgrade verification and candidate-specific historical proof |
