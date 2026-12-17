# Momentum local testing

Run Momentum with synthetic fixtures using the current application checkout. `local_testing` holds the scripts, test cases, and generated QA build files. The fixtures, databases, Android emulator data, and Chrome profile live under `artifacts/` at the repository root.

## Setup

Open Windows PowerShell in `local_testing` inside the app repository. Install Git, Flutter, and Python 3.12 or newer. The launchers use the application files in your current checkout, including local edits.

```powershell
.\scripts\setup.ps1
.\scripts\seed_test_data.ps1
```

Setup uses the Flutter package cache and verifies the offline speech files. Supply an existing model-assets folder with `setup.ps1 -VoiceAssets <directory>`. If setup reports missing assets or dependencies on a fresh machine, prepare them in the app checkout and rerun setup.

```powershell
Push-Location ..
python .\tool\prepare_voice_model.py
flutter pub get
Pop-Location
.\scripts\setup.ps1
.\scripts\seed_test_data.ps1
```

## Launch

| Platform | Command | Requirements |
|---|---|---|
| Chrome | `.\scripts\run_chrome.ps1 -Watch` | Google Chrome and Node.js 22.15 or newer. The dedicated Chrome profile uses `http://127.0.0.1:48207`. |
| Android | `.\scripts\run_android.ps1` | Java, Android SDK, emulator acceleration, and the system image in `artifacts/config/local_test_config.json`. The launcher uses the dedicated emulator and `com.example.momentum.dev`. |
| Native Windows | `.\scripts\run_windows.ps1` | Windows Sandbox and a Flutter-supported Visual Studio C++ toolchain. Close Momentum inside the sandbox before closing the sandbox window. |

The first launch seeds the platform’s QA database. Later launches retain changes. For Android, `-Headless` captures evidence without opening an emulator window, `-CaptureOnly` captures the current screen, and `stop_android.ps1` shuts down the dedicated emulator. Close the Chrome QA window before taking a headless screenshot or changing its database.

From the repository root, `.\local_testing\scripts\android_common.ps1` also starts the Android QA launcher and accepts the same switches as `run_android.ps1`.

Chrome watch mode rebuilds after you save a source, web, asset, or dependency file and refreshes the same QA window after a successful build. The page restarts and reloads the saved records from the same profile. If a build fails, the last successful build stays open while you correct the edit. Close the QA window to stop watching.

An older installation may have a checkout in `workspace/momentum/`. That copy can be removed once you've verified the new setup. The QA data stays in the repository-root `artifacts/` folder.

## Fixtures and backups

`artifacts/test_data/` at the repository root includes 100 tasks, 30 Magic Todo plans, 150 subtasks, 60 journals, 20 reward goals, and 90 productivity dates, plus categories, recurring routines, instructions, Journey entries, mottos, and settings.

`seed_test_data.ps1` saves the ready-to-use Hive database and its inventory in `artifacts/baseline/`. QA launchers and reset commands reuse this baseline. Active QA data lives under `artifacts/storage/`, and named backups live under `artifacts/backups/`. [Artifact folder guide](../artifacts/README.md)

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

Logs, reports, screenshots, build outputs, backups, device images, and browser profiles are generated under local ignored directories. Close the QA app windows and stop the dedicated Android emulator before removing generated data.
