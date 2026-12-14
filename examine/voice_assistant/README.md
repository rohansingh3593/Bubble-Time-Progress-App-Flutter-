# Voice Assistant verification

This audit covers the task form's Add by voice and Update by voice flows, the global Offline voice tasks screen, and Android APK packaging. Application code and existing test assertions are the baseline under test.

- [Test plan and architecture](TEST_PLAN.md)
- [Case catalog and execution fields](TEST_CASES.csv)
- [Android emulator procedure and manual checklist](DEVICE_VERIFICATION.md)
- [Execution report](TEST_EXECUTION_REPORT.md)
- [Failure analysis and recommended fixes](FAILURE_ANALYSIS.md)
- [Coverage and release gates](COVERAGE_REPORT.md)

Run from the repository root in Windows PowerShell.

```powershell
.\script\run_voice_assistant_tests.ps1 -NonInteractive
.\script\run_voice_assistant_tests.ps1 -DeviceId 'emulator-5554' -LiveSpeech -InstallApks
```

Use `-PrepareModel` when the verified model and public PCM sample are missing. Select a disposable emulator with synthetic data and pass its exact ADB serial. The runner verifies the emulator and development APK before deployment, then records the package inventory before and after each operation. `-InstallApks` installs the standalone development APK. `-LiveSpeech` requires an operator and an emulator configured to use the host microphone. The runner asks for deployment approval unless `-ApproveDeviceInstall` is supplied. In `-NonInteractive` runs without that switch, device deployment is skipped.

Each run writes a timestamped directory under `examine/voice_assistant/runs/` containing process logs, `case-results.csv` and `summary.txt`. Use the run CSV for manual observations and link redacted device evidence only. The catalog tracks 42 unique cases. Host group cases summarize overlapping test suites and should not be added to the Dart assertion counts. The runner returns 1 for failed automated checks, 2 for unresolved automated blockers when no check failed, and 0 otherwise. Manual cases retain their status until an operator verifies them, even when a run exits 0.
