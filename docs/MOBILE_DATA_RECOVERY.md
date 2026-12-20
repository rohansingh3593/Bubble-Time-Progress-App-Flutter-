# Momentum mobile data recovery — initial implementation

Keep the original app installed. The Android `safe` release keeps the published
package `com.example.momentum`. The dedicated `recovery` release uses
`com.example.momentum.recovery` and the label Momentum Recovery.
Neither a different package nor ADB can read the old non-debuggable app's private
Hive files. No raw database extraction is claimed.

## Capture on Windows

From repository root with Python 3.9+ and authorized ADB:

    $folder = "$env:USERPROFILE\Momentum-Recovery"
    python tools/data_recovery/recover.py --out $folder init
    python tools/data_recovery/recover.py --out $folder capture tasks --context "Day view YYYY-MM-DD"

Open the original app yourself, navigate or scroll to each screen/date, and
repeat capture for tasks, journals, rewards, productivity, instructions,
settings. Supply actual context. No automatic tapping is implemented; real
UI hierarchy and safe navigation rules are needed first. Use --serial before
the subcommand if required. The tool collects visible old-package accessibility
labels, not screenshots or database bytes. Identical captures are skipped.
Output stays outside the Git checkout.

## Review

Each section JSON contains captures and a records array. Transcribe verified
fields into records; ids are operator-assigned stable identifiers, not recovered
original IDs. Include reviewed:true and evidence:[capture id].
Example task record (synthetic):

    {"id":"task-001","reviewed":true,"evidence":["replace-with-capture-id"],"date":"2026-01-01","task":"Example","description":"","category":"Personal","priority":"Medium","status":"Not Started","done":false,"repeatTask":false,"repeatFrequency":null,"urgent":false,"important":false,"estimatedMinutes":0,"routineEnabled":true,"delegatedTo":null,"hourSlot":null,"colorValue":4280191205}

Journal records require id, reviewed, evidence, date, mood, reflection,
completedTasks, totalTasks and productivityScore. For other sections record
actual visible fields; they are archived only in this initial version, not
converted to live reward, instruction, settings or productivity models.
Do not guess missing values; document missing screens. Task steps, images,
internal IDs, hidden metadata and exact balances are not fully restored.

    python tools/data_recovery/recover.py --out $folder bundle

Bundle validates unique IDs and evidence references; it cannot prove correct
transcription or completeness. One reviewed bundle per new database.
Identical task titles on a date are not assumed to be duplicates.

## Build separately

Prepare the offline voice assets. Use a persistent backed-up signing key for
the recovery package. Configure `MOMENTUM_RECOVERY_KEYSTORE_PATH`,
`MOMENTUM_RECOVERY_KEY_ALIAS`, `MOMENTUM_RECOVERY_KEYSTORE_PASSWORD`, and `MOMENTUM_RECOVERY_KEY_PASSWORD`
in the build environment. The keystore defaults to PKCS12 and
`MOMENTUM_RECOVERY_KEYSTORE_TYPE` can select JKS. Use the same signer if a recovery installation already exists. Keep cloud sync disabled.

    flutter pub get
    flutter build apk --flavor recovery --release --target lib/recovery_main.dart

Check APK package using aapt badging: MUST be com.example.momentum.recovery.
Verify signature with apksigner. Do not install until package verification and
explicit approval. Paste reviewed-import.json using a trusted local workflow,
Validate, then Import. It rejects previously imported IDs, existing journal
dates or existing recovery archive. Writes only to its own Hive box.
Recovery entrypoint appears on each launch; Open Momentum shows normal UI.
After import, open **View recovery archive** to inspect the reviewed reward,
productivity, instruction and settings records in this app. Expand a section
and select a record to see its stored fields and evidence references. Open
Momentum to see active tasks and journals.

Keep the reviewed JSON in an independent private backup. If an import is
interrupted, reopen Momentum Recovery so the import journal can roll back the
partial writes before you retry. Productivity totals may be recomputed from
the restored records. Startup dedupe skips imported IDs.

## Tests

    python -m unittest discover -s tools/data_recovery -p "test_*.py"
    flutter test test/recovery_import_test.dart

Physical-device captures, Flutter compilation, APK signing and actual migration
are not yet validated. Complete model mapping and automated screen navigation
require representative sanitized UI samples. Keep private files local.
