# Phase 09 validation

| Suite or platform | Total | Passed | Failed | Skipped | Evidence |
| --- | ---: | ---: | ---: | ---: | --- |
| Flutter host unit and widget tests | 422 | 421 | 0 | 1 | `flutter test --no-pub --concurrency=4 --reporter expanded`. The opt-in native speech test requires `RUN_NATIVE_VOICE_TEST`. |
| Flutter static analysis | 1 | 1 | 0 | 0 | `flutter analyze --no-pub lib test integration_test tool` reported no issues. |
| Python backend, performance tools and CI guards | 119 | 115 | 0 | 4 | `python -m pytest -q backend tool/ci tool/performance` with a fresh loopback MongoDB replica and synthetic databases. Pytest also reported 65 passing subtests and four dependency deprecation warnings. |
| Settings responsiveness | 32 combinations | 32 | 0 | 0 | The Settings test in the host suite covers eight widths × four text scales. |
| Today responsive Chrome snapshots | 8 | 8 | 0 | 0 | Eight fresh browser contexts. See [viewports](../responsive/MATRIX.md). |
| Today theme and wallpaper sweep | 60 | 60 | 0 | 0 | Twelve palettes × five themes, through the released Settings UI. Verified the 12 asset responses and matched the rendered wallpapers. See [sweep details](../responsive/MATRIX.md#today-themes-and-wallpapers). |
| Release Chrome matched visual audit | 46 views | 46 | 0 | 0 | 22 core states and routes plus the verified profile expansion per build. Chrome 159.0.8154.112. See [matched Chrome images](GALLERY.md). |
| Release Chrome weekly review, Journal reopen and appearance | 6 journeys | 6 | 0 | 0 | One run of each journey per build. Journal text and the selected theme persisted across separate reloads. |
| Flutter screenshot harness | 3 targeted runs | 3 | 0 | 0 | Pinned dark baseline 48 images, candidate 49 each in light and dark, no harness issues. The broad pre-change light baseline had 81 images and 32 recorded Material warnings from the retained legacy dashboard. |
| Chrome bounded navigation soak | 40 measured transitions | 40 | 0 | 0 | Existing Phase 08 runner, 10 measured cycles and 2 warmups, no application errors. |
| Android profile UI | 4 paired routes | 4 | 0 | 0 | Opened Today, Plan, Progress and More offline with the same profile ID and disposable fixture. See [Android images](GALLERY.md). |
| Android profile task persistence | 1 | 1 | 0 | 0 | Created a synthetic task by touch and the on-screen input path. Verified its completion control before and after cold relaunch through the Android view hierarchy. |
| Android synthetic direct offline upgrade | 4 launches | 4 | 0 | 0 | API 37, dedicated `com.example.momentum.upgrade` package. One stage A launch and three cold stage C launches. |
| Windows release build | 1 | 0 | 1 | 0 | `flutter build windows --release --no-pub --dart-define=MOMENTUM_CLOUD_SYNC_ENABLED=false` failed with `Unable to find suitable Visual Studio toolchain`. Native Windows launch and interactions remain unverified. |

## Evidence scope

- The browser build used Flutter release mode and bundled local web resources. `tool/ci/web/ui_audit.mjs` records accessible outlines and route failures as well as screenshots. Chrome starts tests with new IndexedDB and makes requests only to the loopback server.
- The navigation soak completed 40 measured transitions without browser application errors. It ran on a shared host while other work was active. The bounded run confirms repeated entry to Today, Plan, Progress and More. It does not establish a new performance rating or supersede the Phase 08 longer soak limits. [Phase 08 performance](../../../performance/phase08/README.md)
- Android builds and touches were confined to the isolated `com.example.momentum.profile` application on a disposable emulator with airplane mode enabled. The baseline binary came from the verified Phase 08 candidate app source, which matches the pinned Phase 09 baseline in `lib` and `pubspec.yaml`. Android showed a launcher ANR during initial boot and a package-update overlay after installation. Both were cleared on the disposable emulator before the paired shots.
- The repository's direct-offline upgrade matrix used the separately signed disposable upgrade package. A 101 → 103 in-place update migrated schema 4 → 5 and preserved the same canonical data digest and verified secure credential in all four launches. The SHA-256 digest was `3d5e664e7b420e7e0541e1f6369108144d9ca872629a9d64a0399c98daac6d63`. The machine receipt and APKs are local under `.dart_tool/phase09/upgrade/`. Production signing continuity and Phase 08's consecutive sequence were outside this run.
- The focused [Magic Todo, Focus and Voice checks](magic-voice-validation.md) cover native capability gating with synthetic services, rule-based checklist generation, review, export, timers and typed input. The Phase 09 checks do not benchmark model inference or validate a real microphone on physical hardware.
- Tested states include populated and empty Today, filtered emptiness, required-token validation, synthesized model and draft failures, and local retry paths. A full runtime tour of backup and recovery, conflict resolution, all contextual dialogs, and every theme and palette combination on secondary routes remains open. The [accessibility checks](../accessibility/CHECKS.md) and host tests describe narrower coverage.
- All tested data came from synthetic fixtures. The audit used no production account or distributed APK. The evidence consists of screenshots and test cases. Manual screen-reader sessions and interaction recordings remain open.
