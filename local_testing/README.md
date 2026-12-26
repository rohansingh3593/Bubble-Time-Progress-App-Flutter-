# Momentum local testing

Run Momentum with synthetic fixtures using the current application checkout. `local_testing` holds the scripts and test cases. The fixtures, databases, generated QA build files, and test evidence live under `artifacts/` at the repository root.

## Setup

Open Windows PowerShell in `local_testing` inside the app repository. Install Git, Flutter, and Python 3.12 or newer. The launchers use the application files in your current checkout, including local edits.

```powershell
.\scripts\setup.ps1
.\scripts\seed_test_data.ps1
```

Setup restores locked Flutter packages from the local cache when available and downloads any missing packages. It also prepares and verifies the pinned offline speech model. Supply an existing model-assets folder with `setup.ps1 -VoiceAssets <directory>`.

## Launch

| Platform | Command | Requirements |
|---|---|---|
| Chrome | `.\scripts\run_chrome.ps1 -Watch` | Google Chrome and Node.js 22.15 or newer. The dedicated Chrome profile uses `http://127.0.0.1:48207`. |
| Android | `.\scripts\run_android.ps1` | Java, Android SDK, emulator acceleration, and the system image in `artifacts/config/local_test_config.json`. The launcher uses the dedicated emulator and `com.example.momentum.dev`. |
| Native Windows | `.\scripts\run_windows.ps1` | Windows Sandbox and a Flutter-supported Visual Studio C++ toolchain. Close Momentum inside the sandbox before closing the sandbox window. |

The first launch rebuilds a missing synthetic Hive baseline and seeds the platform’s QA database. Later launches retain changes. For Android, `-Headless` captures evidence without opening an emulator window, `-CaptureOnly` captures the current screen, and `stop_android.ps1` shuts down the dedicated emulator. Close the Chrome QA window before taking a headless screenshot or changing its database.

From the repository root, `.\local_testing\scripts\android_common.ps1` also starts the Android QA launcher and accepts the same switches as `run_android.ps1`.

Use `.\scripts\run_android.ps1 -LocalWeb` to open Local Web for the seeded Android QA data. Tap **More → Local Web → Start Local Web** in the QA emulator and enter its pairing code in the browser. [Local Web QA instructions](../docs/guides/local-web.md#use-the-seeded-qa-data)

Chrome watch mode rebuilds after you save a source, web, asset, or dependency file and refreshes the same QA window after a successful build. The page restarts and reloads the saved records from the same profile. If a build fails, the last successful build stays open while you correct the edit. Close the QA window to stop watching.

An older installation may have a checkout in `workspace/momentum/`. That copy can be removed once you've verified the new setup. The QA data stays in the repository-root `artifacts/` folder.

## Fixtures and backups

`artifacts/test_data/` at the repository root includes 115 tasks, 35 Magic Todo plans, 175 subtasks, 65 journals, 25 reward goals, 95 productivity dates, 17 categories, 20 recurring routines, 25 instructions, 17 Journey entries, and 11 mottos. The offline QA profile includes six delegates.

The Travel, Family, Volunteering, Learning, and Maintenance specimens cover scheduled and unscheduled tasks, nested Magic Todo steps, completed and cancelled work, and a paused routine. [Manual test cases](test_cases/manual_matrix.md)

`seed_test_data.ps1` saves the ready-to-use Hive database and its JSON inventory in `artifacts/baseline/`. QA launchers and reset commands reuse this baseline. Active QA data lives under `artifacts/storage/`, named backups live under `artifacts/backups/`, and JSON test results go to `artifacts/reports/`. [Artifact folder guide](../artifacts/README.md)

```powershell
python .\scripts\validate_test_data.py
python .\scripts\generate_test_data.py --replace
.\scripts\seed_test_data.ps1 -RebuildBaseline
```

Use `validate_test_data.py --refresh-manifest` after reviewing fixture edits. Regeneration archives existing JSON. Rebuilding the Hive baseline retains the platform runtime databases until you explicitly reset them.

For Windows and Android, use the backup, reset, and restore scripts with `-Platform windows` or `-Platform android`. Leave the dedicated Android emulator running and close any Windows Sandbox QA session before managing its database.

```powershell
.\scripts\backup_test_data.ps1 -Platform android
.\scripts\reset_test_data.ps1 -Platform android
.\scripts\restore_test_data.ps1 -Platform android -Backup '<backup-folder>'
```

For Chrome, use `run_chrome.ps1 -Backup`, `-Reset`, and `-Restore '<backup-folder>'`. Use the folder name printed by the backup command. Reset and restore save the current QA database first.

## Run checks

```powershell
.\scripts\run_all_tests.ps1
.\scripts\run_all_tests.ps1 -Android -NativeVoice
.\scripts\run_chrome.ps1 -Check
.\scripts\verify_isolation.ps1
```

The default suite runs fixture, Hive, and Flutter tests. Add `-Windows` on a supported machine. The Android functional test checks the seeded Magic Todo workflow. Its `-ExerciseCompletion` option takes a backup before changing a step and restores the prior data afterward. [Manual test cases](test_cases/manual_matrix.md)

Use `verify_isolation.ps1 -CaptureBaseline` before a new audit when the application checkout has intentionally changed. The capture archives the prior comparison snapshot when one exists.

## After cleaning ignored files

Close the QA app windows and stop the dedicated Android emulator before running `git clean -fdX`. That command can delete QA runtime changes, named backups, the browser profile, and the dedicated emulator's files. Copy any QA backups you need outside the checkout first. If cleanup ran while the dedicated QA emulator was open, close that emulator window before running the launcher again.

Rerun the platform launcher or the setup commands above to recreate generated dependencies and the synthetic baseline. Use `verify_isolation.ps1 -CaptureBaseline` to start a new isolation audit if its earlier report was removed.
