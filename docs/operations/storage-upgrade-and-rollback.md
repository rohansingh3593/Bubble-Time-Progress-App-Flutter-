# Momentum storage upgrade and rollback

Momentum uses the existing Hive `tasksBox`. Schema 5 adds a recurring-series ID at field 19 and a local Magic Todo estimate at field 20 while retaining the existing type IDs and fields. Records without a series ID are grouped by normalized title, category, and recurrence. Field 17 stores steps as Hive lists and maps, including optional parent IDs. The reader also accepts the step objects written by schema 3.

## Upgrade

1. Build the update using the existing application ID and compatible Android signing certificate. The release procedure is in the [README](../../README.md#build-an-android-update).
2. On first launch, Momentum opens the box with implicit Hive crash recovery disabled and verifies a snapshot before migration. Older step records are converted and compacted when needed. Momentum then records schema 5.
3. Inspect and restart the updated app. If startup reports a storage problem, preserve the database and the backup. Check available storage and the app version before retrying. An older application build may be unable to read a newer schema.

Native backups sit next to the box, for example `tasksbox.hive.before-schema-1.backup`. Keep the matching `.sha256` receipt with the backup. Momentum verifies that checksum on migration retry and stops if a receipted backup is missing or fails verification. If a legacy backup has no receipt, Momentum can establish one when the backup matches the active database byte for byte. If the source contains later writes, Momentum keeps the earlier snapshot and creates a separate verified snapshot with the source checksum appended to its filename. When the active database is missing or empty and a snapshot or managed attachments remain, startup requests recovery instead of opening an empty database.

The browser stores the snapshot in a separate Hive/IndexedDB box named `tasksbox_before_schema_1` for schema 1. The verified marker records the schema and a content checksum. Legacy browser markers can gain a checksum when their snapshot contents still match the source. If a snapshot remains after the active IndexedDB database goes missing, startup preserves the snapshot and requests recovery. Backups contain personal data and belong in the app's private storage or an approved private backup location.

Native attachment files live in the app-private `attachments/` directory beside the Hive box. Keep that directory with the matching database when retaining or restoring an app-private snapshot. On startup, Momentum checks the saved SHA-256 filename against the bytes before reconnecting a profile, Journey journal, reward, or instruction image in a new storage directory. Readable legacy image paths can still be copied into `attachments/`. The migration verifies a `tasksbox.hive.before-attachments-v1.backup` before it changes image references and retains the originals. If a later repair uses a changed database, its verified snapshot has the current database checksum appended to that filename.

If an image is missing or the restored bytes fail verification, Momentum retains the reference and reports the issue in Settings. If a file occupies the expected location and fails verification, keep it as a separate copy and put a verified original at that location, then reopen Momentum. An older free-form image path needs the original local file or a new selection because the filename alone cannot identify its bytes. Reviewed JSON recovery and browser database backups do not contain native attachment files.

## Historical APK qualification

Use standalone APKs from the actual distribution channel, their independently recorded checksums and public signing certificate, the matching ledger records, and the exact staged candidate and `release.json`. Verify each source with `tool/ci/verify_apk.py --historical` and preserve its JSON identity report. Add the actual `schema_version` observed on that source and its sanitized archive or distribution `provenance` reference. Put those rows in `inventory.json` ordered by increasing Android version code. The inventory must cover the trusted baseline, ledger publications, and all other supported historic APKs in the same package and signing lineage. A historical build with a different package needs its own reviewed data-export and migration procedure. Treat unverified signing lineage and missing distributed APKs as blocked. [Production signing and version verification](android-release.md)

Device work uses dedicated, freshly created `MomentumHistory...` AVDs on isolated QA networks. Use a separate installation per scenario, with no existing Momentum data at first install. Seed the fixture through the historical app and approved QA tools. Use synthetic tasks and attachments. For previously linked storage, seed only disposable legacy metadata. Leave the app's sandbox intact across upgrades. The commands below run in PowerShell and in a POSIX shell with the appropriate Python command. Replace the serial and AVD name with the disposable target you verified using `adb devices -l` and `adb -s <serial> emu avd name`. Check `adb -s <serial> shell pm path com.example.momentum` before the first install to confirm the package is absent. Confirm the old APK was installed before using `install -r`.

```powershell
adb -s emulator-5554 install qa/oldest-shipped.apk
adb -s emulator-5554 shell am start -W -n com.example.momentum/com.example.momentum.MainActivity
# Seed the fixture in the historical app and collect qa/before.json before proceeding.
python tool/ci/historical_android_upgrade.py capture --serial emulator-5554 --avd MomentumHistoryOldest --manifest qa/before.json --output qa/oldest-before.json
adb -s emulator-5554 install -r qa/momentum.apk
adb -s emulator-5554 shell am start -W -n com.example.momentum/com.example.momentum.MainActivity
# Wait for startup and collect qa/first-launch.json before proceeding.
python tool/ci/historical_android_upgrade.py capture --serial emulator-5554 --avd MomentumHistoryOldest --manifest qa/first-launch.json --output qa/oldest-first-launch.json
adb -s emulator-5554 shell am force-stop com.example.momentum
adb -s emulator-5554 shell am start -W -n com.example.momentum/com.example.momentum.MainActivity
```

Use a fresh data snapshot for each capture. Launch and seed the historical app before the first capture, then wait for each subsequent launch to finish storage initialization before collecting its data. Make at least two cold restarts after the first candidate launch, collecting fresh data and a new checkpoint from each process. For consecutive upgrades, collect a check after the intermediate APK before installing the candidate. For low storage, incompatible signer, and package mismatch, collect an additional cold readback of the source after the rejected attempt and before installing the candidate. A different package can install alongside the original, so check package mismatch as rejection of the proposed *in-place* update. Record the original package version and verify that its data remains readable. Keep failure injection, network changes, and signing-negative fixtures in the disposable QA lab. Use the candidate's approved package and certificate for the successful upgrade sequences. Android's package-management behavior and install flags are documented in the [Android Debug Bridge guide](https://developer.android.com/tools/adb).

The fixture manifest is UTF-8 JSON with `schema` set to the observed physical Hive schema and `records` containing a map per category. List the required categories with `python -c "import sys; sys.path.insert(0, 'tool/ci'); from historical_android_upgrade import HISTORICAL_CATEGORIES; print('\n'.join(sorted(HISTORICAL_CATEGORIES)))"`. Key each map by stable record ID, with field-value objects containing full fixture semantics, including relationships, schedules, original timestamps, text, state, pending operations, and attachment `sha256` values computed from the observed file bytes. Word-for-word equivalence of the logical content is required across checkpoints. Normalize only reviewed intentional changes such as movement to a content-addressed attachment path. Record the original and updated schema and transformation in the signed-off operator observations. Use an empty category only when its absence is established from the historical schema or verified fixture configuration. The legacy pending-operation case includes pending records, deletion markers and stored metadata in its fixture. Use at least 1,500 tasks and three attachments for the large data case. Verify that the candidate reaches the app offline and preserves the old local data. Keep secrets out of fixture data.

Collect the raw synthetic snapshot through supported app export plus independent readback for fields the export omits, or through read-only snapshots of the QA emulator's synthetic app data decoded by a schema-aware reader. An ordinary user Android release prohibits private sandbox reads through `run-as`. Plan readback on an explicitly disposable userdebug emulator when the source build's exports cannot cover persistence. Preserve original backup and attachment files and review normalization before generating evidence. If the available source or device cannot expose stable IDs, required fields, or storage behavior for verification, leave that scenario blocked. Keep raw snapshots in the restricted QA workspace. Publish only the sanitized checkpoints and reports. The collector reads Android's package state and hashes the installed APK via ADB. It takes the schema-aware fixture manifest and the scenario-specific observations from the QA operator.

Generate the scenario checklist from the verified inventory and candidate. Add ordered paths to the captured JSON files under each `checkpoints` array and attach sanitized filenames under `observations`. Include the tested network and available storage, recorded migration outcomes, and independent Local Web, startup, or rejection results where applicable. Set each `checks` entry to `true` only after verifying the corresponding observation. Capture matching persisted state after upgrading. Verify that legacy pending records and deletion markers remain present, and that a new Local Web session can pair and edit a synthetic record offline. Collect the comparison before making verification edits. Archive the sanitized observations next to the generated reports so reviewers can match their checksums.

```powershell
python tool/ci/historical_android_upgrade.py plan --candidate qa/release.json --inventory qa/inventory.json --output qa/scenarios.json
python tool/ci/historical_android_upgrade.py assemble --candidate qa/release.json --inventory qa/inventory.json --scenarios qa/scenarios.json --output qa/verified-evidence
```

Assembly generates the candidate-bound `historical-upgrade.json` and hashes the canonical report for every mandatory scenario. It checks installed APK digests, installation continuity, each cold process, fixture counts, and logical data hashes. Owner-approved review of distribution provenance and actual execution remains mandatory. Pre-existing synthetic `.upgrade` receipts and unit test outputs provide separate regression evidence. Review the release checklist before using the historical receipt for production approval.

## Android backups and device transfer

Android backup and Android-to-Android transfer include the current Hive database and managed attachments. The database carries tasks, journals, rewards, instructions, settings, Magic Todo records, and queued offline changes. Android 12 and later require an encryption-capable device for cloud backup. Android-to-Android transfer remains available independently. Android 11 and earlier use the same file allowlist and the protections available from the configured Android backup transport. Android backup availability also depends on device settings and transport quotas. [Android Auto Backup](https://developer.android.com/identity/data/autobackup)

The backup rules also exclude downloaded or unpacked models, caches, transient
files, historical migration snapshots, and old account credentials. Reimport
an optional Magic Todo model on the new device. For a separate verified
migration snapshot, retain the database and its matching attachment directory
through the recovery procedure below.

## Rollback and recovery

Reviewed JSON imports restore tasks and daily journals. The reviewed reward, productivity, instruction, and settings rows stay in the archive. Momentum saves the original database rows before import. If it exits before the import commits, the next startup rolls back the interrupted writes. After that, you can retry the same bundle. Retrying a committed bundle leaves the restored records and archive in place.

- Use a schema 5-compatible rollback build to preserve changes made after the upgrade, including nested steps, estimates, focus and draft data, and distinct same-name routine series. Android still requires a compatible version code and signing identity. To use a schema 4 build, restore the schema 4 snapshot into isolated storage. Keep the upgraded database as a separate copy for changes made after the snapshot.
- To recover a native snapshot, keep the current database and attachments intact. Check the backup against its `.sha256` receipt with `Get-FileHash -Algorithm SHA256 <backup>` on Windows or `sha256sum <backup>` on Linux. For a legacy snapshot without a receipt, establish provenance from an independently trusted copy or saved checksum before using it as recovery evidence. Copy the verified backup as `tasksbox.hive` into a **new, empty** Hive data directory, copy its matching attachments, and verify the copied bytes. Open the isolated directory with a reader that supports the snapshot's schema and compare the expected record IDs, values, relationships and attachment checksums. A schema 3 snapshot needs the schema 3 step adapter.
- Use a separate browser profile or origin for a browser restore. Copy the entries of the verified backup box into the isolated target box using a compatible Momentum build, omitting the `__momentum_backup_verified__` marker. Keep the original profile and both source boxes intact.
- A production restore into the installed app's private sandbox requires a platform-supported restore or distribution procedure. The rehearsal uses isolated data and a separate target directory.

For a rollback release, rebuild the fixes or reverted features against a reader that accepts the installed schema. Reserve a higher Android version code in the release ledger, retain the approved application identity, and exercise the same in-place compatibility matrix on an explicitly authorized disposable target. Capture a manifest immediately before and after the rehearsal with pending writes, attachments, and edits made after the first upgrade included. When a rollback needs an older schema snapshot, compare its isolated data with the retained newer database and export or reconcile subsequent edits before approving any restore.

## Opening databases from previous versions

Momentum continues to open existing Hive databases with the same application
ID, box names, and type adapters. Previous account and pending-write records are
kept in the database for compatibility. Local task records can be opened and
edited immediately, including through Local Web. Preserve a copy of the database
and its matching attachments if you may need the previous version later.
