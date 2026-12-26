# Android compatibility evidence

Treat every result as specific to the model, OS image, ABI and build listed. Android 7.0 (API 24) is the proposed minimum. Verify the merged manifest and review Device catalog for the actual AAB before deciding exclusions. Manufacturer examples below are a sampling plan. Never filter the app using them.

| Device or harness | OS, ABI and form | Build | Result and evidence |
|---|---|---|---|
| Flutter test host | Ubuntu runner, synthetic storage | `7fac2ec` | **PASS** for the 98 targeted cases in [Play checks](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/51993566503). This includes two distinct planner stores and mock Android document selection. |
| Flutter adaptive tests | 320×568, 568×320, 1280×800, 440×800 logical pixels, 150% type | test/play_resizing_test.dart | Check the branch's Play readiness job. Separate 320×480 privacy test uses 200% type. A widget viewport cannot establish fold or TalkBack behavior. |
| Hosted emulator | Android 15 API 35, x86_64, phone | safeDebug, 1.0.1-dev+2 | Check android-acceptance for this revision. A green base job does not count. |
| Two disposable AVDs | Android 15 API 35, x86_64, phone | upgradeRelease 0.0.101+101 through 0.0.103+103 | Require both A→C offline and A→B→C receipts. These are synthetic APKs, separate from historical builds and Play updates. |
| Bundletool specs | API 35, arm64-v8a, armeabi-v7a and x86_64 | playRelease 0.0.1+101 | Inspect bundle.json and play-splits.json from the disposable rehearsal. No device execution is implied. |
| Entry phone | API 24, ARMv7, low storage and low RAM | Actual candidate pending | **NOT RUN**. Test clean offline startup, denied permissions and low-space interruption. |
| Midrange phones | API 29–34, arm64, physical Xiaomi, Motorola, Oppo and Vivo examples | Actual candidate pending | **NOT RUN**. Exercise camera absence, picker cancellation, clock and process changes. |
| Recent phones | API 35, 36 and latest available, arm64, Google, Samsung, OnePlus and Realme examples | Actual candidate pending | **NOT RUN**. Test two-way encrypted transfer between manufacturers using separate QA installations. |
| Large and folding screens | ARM64 Android tablet and foldable, 16 KB arm64 or x86_64 system image | Actual candidate pending | **NOT RUN**. Check split windows, rotation, posture change, hinge area and large fonts. |
| Existing personal installation | Private device, exact ID, version and signer unknown | Unknown | **BLOCKED**. Keep installed and unchanged. Never use for QA. |

## Run for each selected disposable target

1. Record only model, form factor, OS and API, CPU architecture, physical or emulated, page size, build name, version code, source SHA and anonymized results. Confirm a single authorized disposable target with none of the protected packages. Stop on ambiguity. Keep the identity inventory local.
2. Install on a fresh target with system restore off. Work offline with no account. Create tasks by typing and save a note and photo. Check that no unrelated data appears. Reopen twice. Try a second fresh target with no prior app and no developer PC.
3. Deny and revoke microphone and photo access, cancel capture and file picks, and simulate absent model, storage pressure and process death. Keep text entry, existing tasks and photos available. Test voice with a real microphone separately. Verify Play has no network listener. Use only synthetic debug data for isolated laptop pairing, reconnect, expiry, revocation, edits in both directions and conflicts.
4. Resize each screen with a draft, selected date and running timer. Check the full wallpaper, accessible labels, focus order, keyboard, TalkBack, long names and large fonts. Test 12/24 hour time, languages with complex scripts, a DST gap and overlap, midnight, timezone changes and recurring tasks. Confirm no duplicated tasks or rewards.
5. Create two encrypted documents on separate media. Keep the key apart. Compare the source before cutover, preserve any newer edits and repeat the backup when necessary. Verify on an empty second manufacturer's phone. Compare IDs, dates, relationships, all stored fields, counts, balances and file hashes. Try the same archive twice, damage, wrong key, cancellation and interrupted storage. Verify source and destination independently after failure, restart and retry.
6. Only after upload approval install from internal testing and update to a higher code. Compare Play-delivered package and signer, including splits. Restart offline, recheck records and attachments, and verify update without the development PC. Automatic updates depend on Play and device settings. Use a higher-code corrective release if needed. Never downgrade the database. Keep the source intact.

Record PASS, FAIL, BLOCKED or NOT RUN for each case. A failure needs an issue, fix commit and clean rerun. Keep real data, screenshots of users, backup files, identifiers and signing materials out of reports.
