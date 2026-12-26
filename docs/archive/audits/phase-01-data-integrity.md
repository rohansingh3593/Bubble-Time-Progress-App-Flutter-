# Momentum data integrity, Phase 01

Implementation branch `feature/data_integrity_hardening` starts at `develop` commit `c8fa716`. The supplied roadmap findings and 6/10 score served as the baseline. A separate production-readiness audit was unavailable. Verification used synthetic records, temporary Hive and IndexedDB boxes, and disposable MongoDB 8.0.18 instances on loopback.

## A. Issue resolution

| Issue ID | Before status | Fix implemented | Test result | Current status |
|---|---|---|---|---|
| D1 | A queued offline delete removed the other client's newer task. | Persist the observed record ID and revision. Require both in a dedicated, atomic delete. Keep stale intents and show the current task for review. | The two-client test failed with the remote task gone. The fix preserves the newer task and its local estimate on restart. A delete from either client at the current revision removes the record once. Backend tests cover replay and record recreation. [Flutter regression](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/blob/1c71edb219f025c22be48d0a6152e5aebdde3641/test/cloud_sync_test.dart), [backend tests](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/blob/1c71edb219f025c22be48d0a6152e5aebdde3641/backend/test_sync.py) | Verified for updated clients. |
| D2 | The restored database pointed to the old image path despite a matching blob in the new storage directory. | Verify digest-named files against their bytes before rebasing references. Preserve originals and surface unavailable attachments in Settings. | The relocation test reproduced the stale profile path. Profile and photo history, Journey journal, instructions, and rewards recovered across three startups. Wrong bytes and unfamiliar legacy history values were retained. [Attachment tests](../../../test/durable_image_store_test.dart) | Verified for native managed images. |
| D3 | A duplicate owner/task key left an earlier record migrated by the same bulk write. | Preflight identities, then bind and assign the owner in one MongoDB transaction. Fail closed on standalone deployments with pending legacy rows. | Real MongoDB reproduced the partial mutation. The fix preserved records through conflict and interruption. Competing configurations converged on one owner. Retry and fresh-connection checks passed. [Backend tests](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/blob/1c71edb219f025c22be48d0a6152e5aebdde3641/backend/test_sync.py) | Verified on a disposable replica set and standalone instance. |
| D4 | Reopening a partially written import exposed a recovered task alongside the original record. | Flush the before and after images before import writes. Roll back a pending import on startup and accept a retry of a committed bundle without repeating its writes. | Restart after a synthetic interruption exposed partial data on the baseline. After the fix, reloads at the journal, individual row, archive, and rollback boundaries preserved the originals or showed the complete import. [Recovery tests](../../../test/recovery_import_regression_test.dart) | Verified at persistence boundaries. |
| D5 | The browser backup verifier accepted changes to local Magic Todo estimates omitted from the cloud payload. | Compare the full Hive persistence contract, including the fields written by the task adapter, after reading the backup from IndexedDB. | Chrome reproduced the false verification. The fixed verifier rejected the altered estimate and verified a clean retry. Restoring to a third IndexedDB box preserved all task fields, nested steps, identities, and metadata after reopening. [Browser regression](../../../test/hive_migration_backup_browser_test.dart) | Verified in Chrome IndexedDB. |

## B. Changed files

| File | Modification | Reason | Compatibility impact |
|---|---|---|---|
| [backend/main.py](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/blob/1c71edb219f025c22be48d0a6152e5aebdde3641/backend/main.py) | Guarded delete and transactional ownership migration | Prevent stale deletion, partial migration, and competing owner assignment | The legacy delete route is still callable. Pending owner migration needs a transaction-capable topology. |
| [backend/test_sync.py](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/blob/1c71edb219f025c22be48d0a6152e5aebdde3641/backend/test_sync.py) | Conditional delete and MongoDB migration regressions | Verify concurrency, rollback, retry, and persistence | Real MongoDB tests use opt-in loopback ports. |
| [api_client.dart](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/blob/1c71edb219f025c22be48d0a6152e5aebdde3641/lib/services/api_client.dart) | Dedicated conditional-delete request | Ensure an older server cannot ignore the precondition | The legacy request remains available for existing callers. |
| [hive_service.dart](../../../lib/services/hive_service.dart) | Persist revisions, review conflicted deletes, rebase attachment paths, and roll back imports on startup | Apply the safeguards at the normal persistence and sync entry points | Reads existing pending-list and known-task layouts. |
| [durable_image_store.dart](../../../lib/services/durable_image_store.dart) | Verify copied and restored bytes and preserve legacy profile data | Resolve links after relocating storage without overwriting an original | Supports existing free-form image paths when the original is readable. |
| [home_views.dart](../../../lib/screens/home_views.dart) | Add an attachment recovery notice in Settings | Tell users how to recover unavailable files | Existing Settings navigation and app backgrounds are reused. |
| [task_adapter.dart](../../../lib/models/task_adapter.dart) | Use a single persisted-field map for adapter writes and comparisons | Check every field using the same contract that Hive writes | Uses Hive type ID 0 and fields 0–20 in their original order. |
| [hive_persistence_value.dart](../../../lib/services/hive_persistence_value.dart) | Compare persisted values recursively at Hive's precision | Detect changes across actual Hive rereads | Includes nested collections, model fields, binary values, and date/time metadata. |
| [hive_migration_backup.dart](../../../lib/services/hive_migration_backup.dart) | Verify reopened browser snapshots using persisted fields | Include local-only values in backup integrity checks | Retains the existing backup box and completion-marker format. |
| [recovery_import_journal.dart](../../../lib/services/recovery_import_journal.dart) | Durable journal with guarded, repeatable rollback | Recover safely after interruption | Adds a reserved Hive metadata key for pending imports. |
| [recovery_import_service.dart](../../../lib/services/recovery_import_service.dart), [recovery_main.dart](../../../lib/recovery_main.dart) | Journal reviewed imports and recognize completed retries | Preserve existing data and avoid duplicate imports | Uses the existing reviewed JSON format and archive layout. |
| [cloud_sync_test.dart](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/blob/1c71edb219f025c22be48d0a6152e5aebdde3641/test/cloud_sync_test.dart), [durable_image_store_test.dart](../../../test/durable_image_store_test.dart) | Device-independent sync and relocation regressions | Verify conflict and attachment preservation after restart | Synthetic fixtures in temporary storage. |
| [recovery_import_regression_test.dart](../../../test/recovery_import_regression_test.dart), [recovery_import_test.dart](../../../test/recovery_import_test.dart), [recovery_screen_test.dart](../../../test/recovery_screen_test.dart) | Capture persistence boundaries and verify retry behavior | Verify recovery through the import entry point and startup | Synthetic fixtures in temporary storage. |
| [hive_migration_backup_browser_test.dart](../../../test/hive_migration_backup_browser_test.dart) | Inject an IndexedDB backup write fault and test recovery | Prove that local-only metadata is verified | Browser-only test using isolated boxes. |
| [STORAGE_UPGRADE_AND_ROLLBACK.md](../../operations/storage-upgrade-and-rollback.md) | Document relocation and interrupted-import recovery | Provide usable recovery instructions | Covers existing native and browser storage layouts. |
| [DATA_INTEGRITY_PHASE_01.md](phase-01-data-integrity.md) | Publish regression evidence and preservation findings | Document release limits and the merge decision | Documentation only. |

## C. Test execution

| Test suite | Total | Passed | Failed | Skipped | Evidence |
|---|---:|---:|---:|---:|---|
| Flutter cloud sync | 28 | 28 | 0 | 0 | `test/cloud_sync_test.dart` results in the final Flutter VM run. |
| Flutter attachment, journal, instruction, and local data | 31 | 31 | 0 | 0 | `flutter test --no-pub --concurrency=2 test/durable_image_store_test.dart test/journal_recovery_widget_test.dart test/instruction_model_regression_test.dart test/local_data_regression_test.dart` |
| Flutter recovery and local data | 49 | 49 | 0 | 0 | Recovery regression, import service, recovery screen, and local data results in the final Flutter VM run. |
| Complete Flutter VM suite | 329 | 328 | 0 | 1 | `flutter test --no-pub --concurrency=2 --machine`. The native voice fixture is opt-in. |
| Opt-in native voice fixture | 1 | 1 | 0 | 0 | `flutter test --no-pub --dart-define=RUN_NATIVE_VOICE_TEST=true test/offline_voice_native_test.dart`. The pinned test sample was prepared separately. |
| Chrome IndexedDB | 1 | 1 | 0 | 0 | `flutter test --no-pub --platform chrome --no-test-assets test/hive_migration_backup_browser_test.dart` |
| Complete Python regression suite | 51 | 51 | 0 | 0 | `python -m pytest -q backend/test_sync.py tools/data_recovery/test_recover.py tool/ci/test_coverage.py tool/ci/test_production_release.py`. Another 23 subtests passed. |

Rows overlap. Static analysis passed for all 16 changed Dart files. The Python test client needed `httpx2` in the disposable test environment with the CI-pinned Starlette version. The Chrome run used a temporary Flutter runner copy to fix Windows path separators when serving CanvasKit. The complete Python invocation set `MOMENTUM_TEST_MONGO=1`, `MOMENTUM_TEST_MONGO_PORT=37017`, and `MOMENTUM_TEST_MONGO_REPLICA_PORT=37018` for the disposable instances. Local run logs are in `ci-results/data-integrity-phase-01/`.

## D. Data preservation

| Data category | Before | After | Integrity status |
|---|---|---|---|
| Tasks | Original local task, peer-edited cloud task, reviewed recovery rows | Original retained, newer task preserved on conflict, reviewed IDs restored once | Verified on restart |
| Subtasks | Nested checklist and stable parent and child IDs | Nested checklist synced and included in verified persistence fields | Verified in sync and backup tests |
| Magic Todo records | Local estimate and checklist | Local estimate survives delete review, and estimates are compared with all persisted fields in a restored browser snapshot | Verified in isolated Hive and Chrome IndexedDB |
| Journals | Existing daily rows plus reviewed journal and Journey image | Existing journal conflict blocked, reviewed journal restored once, Journey image verified and rebased | Verified on restart |
| Productivity records | Existing task totals and reviewed productivity rows | Dirty date totals recalculated after import. Reviewed productivity stays archived. | Verified via recovery and local-data suites |
| Rewards | Locally stored reward, image references, reviewed reward data | Verified images recovered. Reviewed reward data stays archived. | Verified in attachment and local-data suites |
| Instructions | Local records, images, option attachments, reviewed instruction data | Attachment bytes verified and references rebased. Reviewed instruction data stays archived. | Verified in attachment and instruction suites |
| Settings | Existing test settings and reviewed settings rows | Existing settings retained, reviewed settings kept in archive | Verified across interrupted imports |
| Attachments | Original directory and copied blobs in isolated storage | Matching bytes verified. Corrupt blobs and original files retained. | Verified across three starts |
| Pending sync operations | Queued edits, creates, and offline deletes | Resolved operations acknowledged once. Conflicting intent persisted for review. | Verified across restart and reconnect |

## E. Rating and merge readiness

| Evaluation area | Previous rating | Target rating | Verified new rating | Reason |
|---|---:|---:|---|---|
| Data integrity | 6/10 | 9/10 | 8/10 assessment | All five targeted defects passed synthetic regression verification. Legacy unconditional deletes, older browser markers, and deployment-specific migration prerequisites keep the production-wide 9/10 target unverified. |

PR summary. Fence offline deletes by record identity and revision, recover portable image references, make owner migration atomic, roll back interrupted Hive imports, and verify IndexedDB snapshots against the full local storage contract.

Outstanding deployment risks

- Legacy clients still use unconditional deletion. Updated clients retain a pending intent if an earlier app queued it without a revision, if the record lacks a verifiable revision, or if the older backend lacks the guarded route.
- Standalone MongoDB with unowned tasks requires a transaction-capable deployment before migration can proceed. Ownership assigned before this fix needs reconciliation if the previous migration stopped partway. The verification used a replica set.
- Native attachment recovery depends on the matching bytes. Daily journal rows have no image field in the current schema. Journey journal images were exercised. Browser database backups and reviewed JSON carry database records. Native attachment bytes require the matching directory.
- Recovery import verification covers interruptions at the persistence boundaries and rejects divergent touched rows. File-level Hive corruption requires the documented backup recovery path.
- Browser backups carrying an older completion marker retain their original validation status. New backups use the complete persistence check.

Merge recommendation. Review the branch as a single change and confirm the backend-first rollout and MongoDB topology before merging for production deployment. The browser regression and replica-set tests ran as separate checks in disposable environments.
