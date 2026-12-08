# Voice Assistant verification

This audit covers the task form's Add by voice and Update by voice flows, the global Offline voice tasks screen, and Android APK packaging. Application code and existing test assertions are the baseline under test.

- [Test plan and architecture](TEST_PLAN.md)
- [Case catalog and execution fields](TEST_CASES.csv)
- [Physical Android procedure and manual checklist](DEVICE_VERIFICATION.md)
- [Execution report](TEST_EXECUTION_REPORT.md)
- [Failure analysis and recommended fixes](FAILURE_ANALYSIS.md)
- [Coverage and release gates](COVERAGE_REPORT.md)

Run from the repository root in Windows PowerShell.

```powershell
.\script\run_voice_assistant_tests.ps1 -NonInteractive
.\script\run_voice_assistant_tests.ps1 -DeviceId '<ADB_SERIAL>' -LiveSpeech -InstallApks
```

Use `-PrepareModel` when the verified model and public PCM sample are missing. The runner asks before any device deployment unless the operator explicitly passes `-ApproveDeviceInstall`. `-NonInteractive` leaves deployments unapproved unless that switch is also supplied. `-LiveSpeech` requires an operator near the phone. With multiple connected handsets, pass the exact ADB serial. The runner rejects the common emulator identifiers and properties. Confirm the selected handset is physical.

Each run writes a timestamped directory under `examine/voice_assistant/runs/` containing process logs, `case-results.csv` and `summary.txt`. Use the run CSV for manual observations and link redacted device evidence only. The catalog tracks 42 unique cases. Host group cases summarize overlapping test suites and should not be added to the Dart assertion counts. The runner returns 1 for failed automated checks, 2 for unresolved automated blockers when no check failed, and 0 otherwise. Manual cases retain their status until an operator verifies them, even when a run exits 0.
