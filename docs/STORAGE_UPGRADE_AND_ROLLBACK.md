# Momentum storage upgrade and rollback

Momentum uses the existing Hive `tasksBox`. Schema 5 adds a recurring-series ID at field 19 and a local Magic Todo estimate at field 20 while retaining the existing type IDs and fields. Records without a series ID are grouped by normalized title, category, and recurrence. Field 17 stores steps as Hive lists and maps, including optional parent IDs. The reader also accepts the step objects written by schema 3.

## Upgrade

1. Build the update using the existing application ID and compatible Android signing certificate. The release procedure is in the [README](../README.md#build-an-android-update).
2. On first launch, Momentum opens the box with implicit Hive crash recovery disabled and verifies a snapshot before migration. Older step records are converted and compacted when needed. Momentum then records schema 5.
3. Inspect and restart the updated app. If startup reports a storage problem, preserve the database and the backup. Check available storage and the app version before retrying. An older application build may be unable to read a newer schema.

Native backups sit next to the box, for example `tasksbox.hive.before-schema-1.backup`. A validated backup is retained on a migration retry. The browser stores the snapshot as a separate Hive/IndexedDB box named `tasksbox_before_schema_1` for schema 1. The backup contains personal data and belongs in the app's private storage or an approved private backup location.

Native attachment files live in the app-private `attachments/` directory beside the Hive box. Keep that directory with the matching database when retaining or restoring an app-private snapshot. On startup, Momentum checks the saved SHA-256 filename against the bytes before reconnecting a profile, Journey journal, reward, or instruction image in a new storage directory. Readable legacy image paths can still be copied into `attachments/`. The migration verifies a `tasksbox.hive.before-attachments-v1.backup` before it changes image references and retains the originals.

If an image is missing or the restored bytes fail verification, Momentum retains the reference and reports the issue in Settings. If a file occupies the expected location and fails verification, keep it as a separate copy and put a verified original at that location, then reopen Momentum. An older free-form image path needs the original local file or a new selection because the filename alone cannot identify its bytes. Reviewed JSON recovery and browser database backups do not contain native attachment files.

## Android backups and device transfer

Android backup and Android-to-Android transfer include the current Hive database and managed attachments. The database carries tasks, journals, rewards, instructions, settings, Magic Todo records, and queued offline changes. Android 12 and later require an encryption-capable device for cloud backup. Android-to-Android transfer remains available independently. Android 11 and earlier use the same file allowlist and the protections available from the configured Android backup transport. Android backup availability also depends on device settings and transport quotas. [Android Auto Backup](https://developer.android.com/identity/data/autobackup)

The Android Keystore key and encrypted cloud sync credential stay with the original installation. After restoring, open Momentum and reconnect to the same sync account before sending pending changes. The rule also excludes downloaded or unpacked models, caches, transient files, and historical migration snapshots. Reimport an optional Magic Todo model on the new device. For a separate verified migration snapshot, retain the database and its matching attachment directory through the recovery procedure below.

## Rollback and recovery

Reviewed JSON imports restore tasks and daily journals. The reviewed reward, productivity, instruction, and settings rows stay in the archive. Momentum saves the original database rows before import. If it exits before the import commits, the next startup rolls back the interrupted writes. After that, you can retry the same bundle. Retrying a committed bundle leaves the restored records and archive in place.

- Use a schema 5-compatible rollback build to preserve changes made after the upgrade, including nested steps, estimates, focus and draft data, and distinct same-name routine series. Android still requires a compatible version code and signing identity. To use a schema 4 build, restore the schema 4 snapshot into isolated storage. Keep the upgraded database as a separate copy for changes made after the snapshot.
- To recover a native snapshot, keep the current database intact. Copy the backup as `tasksbox.hive` into a **new, empty** Hive data directory and verify the copy byte-for-byte against the backup. Open that directory with an app build that supports the snapshot's original schema and check representative tasks, notes, and settings. A schema 3 snapshot still needs a build with the schema 3 step adapter. The snapshot contains data as of the migration, so keep the current app data for changes made later.
- Use a separate browser profile or origin for a browser restore. Copy the entries of the verified backup box into the isolated target box using a compatible Momentum build, omitting the `__momentum_backup_verified__` marker. Keep the original profile and both source boxes intact.
- A production restore into the installed app's private sandbox requires a platform-supported restore or distribution procedure. The rehearsal uses isolated data and a separate target directory.

## Cloud sync after upgrade

The migration keeps valid remote mappings. When multiple local tasks have claimed a legacy name-based key, those tasks get separate stable remote keys. Settings reports the shared remote keys that need review. The clients leave the ambiguous server records in place and avoid importing them as new tasks. Each repaired task can sync on its next local save. If earlier clients overwrote history at a shared key, compare the retained local snapshot and server backups to recover it before explicitly reconciling that record.

Deploy the updated API before enabling sync in updated clients. Settings distinguishes a completed sync from a connection with unresolved records or writes. Valid records still download when other rows need correction. Logs identify rejected rows by position and validation reason without printing task content.

New queued edits send changed fields with a server revision check. Non-overlapping edits can sync together. When two edits change the same field, the client keeps its local edit pending and reports an unresolved write. Pending edits from older builds that lack a comparison record require review when they differ from the server.

Linked databases record local changes even when the build has cloud sync disabled. On Android, an encrypted saved token is scoped to the linked server and owner and is verified during reconnection. Upgrading from a build that kept the token in memory requires one sign-in before session restore becomes available. The secure credential file is outside the Hive backup. A restore into a different install may require signing in again.

The client records ownership of synchronized tasks as it observes them. Only a complete, valid snapshot from the linked account can remove those tasks. An absence from a legacy list, failed fetch, partial response or snapshot with unresolved rows leaves local tasks intact. Tasks missing from the server before the client records their ownership stay local. A queued edit to a verified remote deletion also stays local for review and cannot recreate the deleted server record.

Run the local storage, sync and Android package guard regressions with `test/run_phase3_regressions.ps1 -Python <backend-python>` after resolving Flutter dependencies and installing the backend requirements and pytest in the selected Python environment. The regression suite uses temporary data and simulated Android commands. See [repository checks](CI.md) for emulator verification.
