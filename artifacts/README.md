# Test data artifacts

This folder sits at the repository root alongside `Momentum_Local_Testing`. Run `.\Momentum_Local_Testing\scripts\seed_test_data.ps1` from the root after setup to prepare the saved dataset.

| Folder | Contents |
| --- | --- |
| `test_data/` | Versioned synthetic JSON fixtures and their checksum manifest. |
| `baseline/` | `tasksbox.hive`, the seeded database, plus `baseline.json` with its app commit and checksums and `inventory.json` with the verified record counts. |
| `backups/` | Named database snapshots, prior baselines saved when rebuilding, and fixture JSON archived during regeneration. |
| `storage/` | The Windows QA database, the Chrome QA profile, and the dedicated Android emulator's data. |

Chrome, Windows, and Android use the baseline to populate their own QA databases. Restore a snapshot with its platform's restore command and the printed folder name. The seed command can move a verified baseline from the old `Momentum_Local_Testing/storage/baseline/` location. Restore commands also accept snapshots in `Momentum_Local_Testing/backups/`.

Generated files in this folder stay local. The versioned fixtures can recreate the baseline on another checkout of the pinned app version.
