# Test data artifacts

This folder sits at the repository root alongside `local_testing`. Run `.\local_testing\scripts\seed_test_data.ps1` from the root after setup to prepare the saved dataset.

| Folder | Contents |
| --- | --- |
| `config/` | The settings used by the local QA launchers and fixture checks. |
| `test_data/` | Versioned synthetic JSON fixtures and their checksum manifest. |
| `baseline/` | `tasksbox.hive`, the seeded database, plus `baseline.json` with its fixture identity and checksums and `inventory.json` with the verified record counts. |
| `backups/` | Named database snapshots, prior baselines saved when rebuilding, and fixture JSON archived during regeneration. |
| `storage/` | The Windows QA database, the Chrome QA profile, and the dedicated Android emulator's data. |
| `reports/` | JSON fixture validation, inventory checks, test results, and platform QA reports. |
| `logs/` and `screenshots/` | Console output, Chrome JSON console logs, and captured screenshots. |
| `workspace/` | Generated QA builds, JSON build checksums, and tool caches. |

Chrome, Windows, and Android use the baseline to populate their own QA databases. Restore a snapshot with its platform's restore command and the printed folder name. The seed command can move a verified baseline from `local_testing/storage/baseline/`. Restore commands also accept snapshots in `local_testing/backups/`.

Generated files in this folder stay local. The versioned fixtures can recreate the baseline using the app checkout.
