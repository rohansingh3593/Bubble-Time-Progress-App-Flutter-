# Momentum storage upgrade and rollback

Momentum uses the existing Hive `tasksBox`. Schema 4 keeps the task adapter's type ID and the existing field numbers. Field 17 now stores steps using Hive lists and maps. The reader also accepts the registered step objects written by schema 3. Task and step IDs, notes, completion data, and unrelated box entries are retained.

## Upgrade

1. Build the update using the existing application ID and compatible Android signing certificate. The release procedure is in the [README](../README.md#build-an-android-update).
2. On first launch, Momentum opens the box with implicit Hive crash recovery disabled. It creates and verifies a snapshot before replaying pending moves or rewriting records. Hive compacts superseded frames after flushing the migrated records, and Momentum then records schema 4.
3. Inspect and restart the updated app. If startup reports a storage problem, preserve the database and the backup. Check available storage and the app version before retrying. An older application build may be unable to read a newer schema.

Native backups sit next to the box, for example `tasksbox.hive.before-schema-1.backup`. A validated backup is retained on a migration retry. The browser stores the snapshot as a separate Hive/IndexedDB box named `tasksbox_before_schema_1` for schema 1. The backup contains personal data and belongs in the app's private storage or an approved private backup location.

## Rollback and recovery

- Prefer a rollback build that retains the schema 4 reader and writer. Android still requires an installable version code and the distribution signing identity. This preserves post-upgrade changes, including typed steps. The schema 4 format was also checked with the original `main` reader in an isolated store. That reader can open tasks but it can discard feature-only fields when it rewrites records, so use it for inspection only.
- To recover a native snapshot, keep the current database intact. Copy the backup as `tasksbox.hive` into a **new, empty** Hive data directory and verify the copy byte-for-byte against the backup. Open that directory with an app build that supports the snapshot's original schema and check representative tasks, notes, and settings. A schema 3 snapshot still needs a build with the schema 3 step adapter. The snapshot contains data as of the migration, so keep the current app data for changes made later.
- Use a separate browser profile or origin for a browser restore. Copy the entries of the verified backup box into the isolated target box using a compatible Momentum build, omitting the `__momentum_backup_verified__` marker. Keep the original profile and both source boxes intact.
- A production restore into the installed app's private sandbox requires a platform-supported restore or distribution procedure. The rehearsal uses isolated data and a separate target directory.

## Cloud sync after upgrade

The migration keeps valid remote mappings. When multiple local tasks have claimed a legacy name-based key, those tasks get separate stable remote keys. Settings reports the shared remote keys that need review. The clients leave the ambiguous server records in place and avoid importing them as new tasks. Each repaired task can sync on its next local save. If earlier clients overwrote history at a shared key, compare the retained local snapshot and server backups to recover it before explicitly reconciling that record.

Deploy the updated API before enabling sync in updated clients. Settings distinguishes a completed sync from a connection with unresolved records or writes. Valid records still download when other rows need correction. Logs identify rejected rows by position and validation reason without printing task content.

The client records ownership of synchronized tasks as it observes them. Only a complete, valid snapshot from the linked account can remove those tasks. An absence from a legacy list, failed fetch, partial response or snapshot with unresolved rows leaves local tasks intact. Tasks missing from the server before the client records their ownership stay local. A queued edit to a verified remote deletion also stays local for review and cannot recreate the deleted server record.

Run the local storage, sync and Android package guard regressions with `test/run_phase3_regressions.ps1 -Python <backend-python>` after resolving Flutter dependencies and installing the backend requirements and pytest in the selected Python environment. The regression suite uses temporary data and simulated Android commands. See the [guarded Android workflow](../examine/voice_assistant/DEVICE_VERIFICATION.md) for emulator verification.
