# Phase 08 performance qualification

> Historical reference. Backend procedures and cloud-sync results describe the
> code preserved on `feature/future-backend`. See [current architecture](architecture.md)
> and [repository checks](CI.md) for the local-only branch.

The implementation is on `feature/performance_optimization`, based on the freshly fetched `develop` commit `76e359e5df6ac357a56888c2c1da658913d5e13c`. Candidate measurements identify the working-tree build or source digest. All benchmarks use synthetic records or a fresh empty store.

The host is Windows 11 build 26300, x64, with an Intel Core i5-12500H, 16 logical CPUs, and 16.85 GB of RAM. Local Flutter builds use Flutter 3.50.2 and Dart 3.14.2. Chrome 159.0.8154.112 runs release JavaScript on loopback. The storage benchmark takes 25 samples after 3 warmups per volume. The full-app Chrome launch benchmark takes 10 pairs after 2 warmup pairs, with a fresh isolated context followed by a reload in that context. The FastAPI benchmark uses Python 3.12, MongoDB 9.0.9 and loopback, with 25 samples after 5 warmups. The local host ran builds and tests concurrently during some captures. The raw distributions preserve that variance.

## A. Performance bottlenecks

| Issue | Component | Bottleneck and root cause | Severity | Change | Status |
|---|---|---|---|---|---|
| P1, PF03–PF05, PF08–PF09 | Hive and task search | Startup projected all historical tasks to discover whether daily snapshots needed repair. Search built journal rows it subsequently discarded. | High | Detect missing snapshots and repair markers before projecting history. Read task-only projections for title search and reuse the search term when normalization yields the same text. | Release IndexedDB measurements and restart regression |
| P2, PF02 | Android benchmarking | The startup script could force-stop the production application. Existing acceptance performed package verification too late. | High | Check package identity, connection, transport, disposable opt-in and inventory before the first device mutation. | Automated guard tests |
| PF10 | Owner-scoped snapshot | FastAPI recursively re-encoded the already JSON-ready task payload before rendering. | High at large volumes | Render the JSON response directly with a compatibility fallback for BSON types in legacy rows. | Paired MongoDB benchmark |
| PF11 | Sync refresh | Already-debounced socket events could accumulate full pulls behind an in-flight snapshot. | Medium | Recheck pending refresh demand at queue execution while preserving explicit pulls and queued writes. | Controlled slow-link regression |
| PF14 | Web deployment size | Web bundled offline speech model weights although microphone capture is supported on Android and Windows. | High | Scope the speech assets to their supported platforms. | Release artifact comparison |
| PF06–PF07, PF12–PF13, PF15 | Rendering, native runtime and long sessions | Device frame, resource and stability profiles are required to rank bottlenecks. | Open | Profiled candidate raster, offline rewrite and cancellation, and the Windows decoder. | Physical-device comparison and long-session qualification remain open |

## B. Before-and-after comparison

All latencies below are milliseconds. The improvement column uses the median. Raw reports include warmups, sample counts and runtime context.

| Metric | Dataset | Before median | After median | Before p95 | After p95 | Improvement | Evidence |
|---|---:|---:|---:|---:|---:|---:|---|
| Owner snapshot | 100 | 19.35 | 11.04 | 21.69 | 12.94 | 43.0% | [Before](performance/phase08/backend-before.json), [after](performance/phase08/backend-after.json) |
| Owner snapshot | 1,000 | 108.06 | 30.21 | 162.40 | 60.03 | 72.0% | Same ASGI and MongoDB fixture |
| Owner snapshot | 5,000 | 625.62 | 132.28 | 909.36 | 229.35 | 78.9% | Same ASGI and MongoDB fixture |
| Owner snapshot | 10,000 | 1,409.15 | 370.21 | 1,703.57 | 607.77 | 73.7% | Median Python CPU 1,031.25 to 234.38 ms |
| Task title search | 100 | 2.2 | 1.1 | 4.2 | 1.8 | 50.0% | [Before](performance/phase08/storage-before.json), [after](performance/phase08/storage-after.json) |
| Task title search | 1,000 | 8.8 | 4.9 | 11.3 | 6.9 | 44.3% | Same release IndexedDB fixture |
| Task title search | 5,000 | 14.0 | 10.8 | 19.4 | 13.9 | 22.9% | Same release IndexedDB fixture |
| Task title search | 10,000 | 18.5 | 14.4 | 22.5 | 18.5 | 22.2% | Same release IndexedDB fixture |
| Snapshot readiness check after Hive opened | 100 | 3.2 | 1.0 | 6.1 | 1.7 | 68.8% | [Before](performance/phase08/snapshot-readiness-before.json), [after](performance/phase08/snapshot-readiness-after.json) |
| Snapshot readiness check after Hive opened | 1,000 | 10.4 | 3.6 | 11.4 | 4.4 | 65.4% | Identical warmed snapshot fixture |
| Snapshot readiness check after Hive opened | 5,000 | 11.8 | 2.6 | 12.9 | 3.3 | 78.0% | Identical warmed snapshot fixture |
| Snapshot readiness check after Hive opened | 10,000 | 15.2 | 3.1 | 16.3 | 3.4 | 79.6% | Identical warmed snapshot fixture |
| Storage initialization | 10,000 | 408.7 | 369.6 | 545.8 | 526.6 | 9.6% observed | Startup timing varied between runs |
| Complete history projection | 10,000 | 15.0 | 15.9 | 33.8 | 20.1 | −6.0% | Mixed median and tail |
| Today occurrence projection | 10,000 | 26.8 | 25.9 | 35.1 | 31.8 | 3.4% observed | Same release IndexedDB fixture |
| Daily productivity calculation | 10,000 | 16.9 | 15.6 | 24.1 | 19.0 | 7.7% observed | Same release IndexedDB fixture |
| Automatic follow-up sync requests | One held snapshot, two socket notifications | 2 GETs | 1 GET | — | — | 50% fewer | Explicit initial and drain requests held fixed. The same remote edit converged once. |
| Chrome fresh-context first frame | 0 tasks | 1,906 | 2,399 | 2,217 | 3,271 | −25.8% observed | [Before](performance/phase08/web-launch-before.json), [after](performance/phase08/web-launch-after.json) |
| Chrome fresh-context Today readiness | 0 tasks | 2,400 | 2,979 | 2,647 | 3,883 | −24.1% observed | Synthetic isolated Chrome contexts |
| Chrome reload first frame | 0 tasks | 1,011 | 1,474 | 1,363 | 2,160 | −45.8% observed | Same-context reload and fresh IndexedDB per pair |
| Chrome reload Today readiness | 0 tasks | 1,317 | 1,887 | 1,706 | 2,738 | −43.3% observed | Same-context reload and fresh IndexedDB per pair |
| Chrome fresh-context first frame, reversed repeat | 0 tasks | 692 | 684 | 732 | 734 | Near baseline | [Before](performance/phase08/web-launch-reversed-before.json), [after](performance/phase08/web-launch-reversed-after.json) |
| Chrome fresh-context Today readiness, reversed repeat | 0 tasks | 848 | 836 | 886 | 876 | Near baseline | Candidate first on the same host |
| Chrome reload first frame, reversed repeat | 0 tasks | 327 | 322 | 349 | 336 | Near baseline | Candidate first on the same host |
| Chrome reload Today readiness, reversed repeat | 0 tasks | 432 | 422 | 476 | 455 | Near baseline | Candidate first on the same host |
| Android process-cold launch | 0 tasks | 2,354 | 1,577 | 3,629 | 1,942 | 33.0% observed | [Profile emulator samples](performance/phase08/android-startup.json) |
| Android activity-warm launch | 0 tasks | 1,399 | 934 | 1,627 | 1,279 | 33.2% observed | Same emulator and ActivityManager timer |
| Android process-cold launch, reversed repeat | 0 tasks | 1,546 | 1,374 | 2,050 | 1,821 | 11.1% observed | Cleaner candidate packaging and a quieter host |
| Android activity-warm launch, reversed repeat | 0 tasks | 856.5 | 854.0 | 1,138 | 957 | 0.3% observed | Warm median was essentially flat |
| Web deployment files | Empty app build | 261,269,993 B | 100,656,679 B | — | — | 61.5% smaller | Identical application JavaScript in the packaging-only comparison. [Artifact inventory](performance/phase08/web-packaging.json) |

At 10,000 tasks per owner the snapshot examined 10,000 index keys and documents using the existing owner/task index. The point lookup examined one key and one document. The measured index behavior supported retaining the current index. An independent 100-row legacy migration fixture on a disposable replica set measured 153.36 ms median and 288.53 ms p95 for preflight, migration and commit combined. [Migration samples](performance/phase08/backend-migration.json)

## C. Large-dataset scalability

The Chromium fixture exercises IndexedDB and the same service APIs as the app. It includes archived date buckets, pending and completed tasks, recurring series, nested steps, 30 journals and their derived snapshots. It verifies task writes and reopens the store. Rewards, instructions and attachments are exercised by the separate host storage and recovery regression suites.

Candidate median and p95 latency in milliseconds for the first paired run.

| Tasks | Storage initialization | Raw Hive open | Title search | Task edit | Full history retrieval | Peak process memory |
|---:|---:|---:|---:|---:|---:|---|
| 100 | 33.4 / 61.5 | 29.0 / 39.3 | 1.1 / 1.8 | 5.5 / 7.8 | 2.1 / 3.0 | Unmeasured |
| 1,000 | 130.6 / 356.0 | 115.4 / 511.1 | 4.9 / 6.9 | 13.3 / 23.4 | 7.5 / 9.6 | Unmeasured |
| 5,000 | 333.1 / 563.9 | 295.5 / 472.4 | 10.8 / 13.9 | 32.3 / 41.2 | 12.4 / 16.3 | Unmeasured |
| 10,000 | 369.6 / 526.6 | 382.3 / 515.4 | 14.4 / 18.5 | 41.5 / 47.7 | 15.9 / 20.1 | Unmeasured |

The 5,000-task raw Hive open median rose from 218.2 to 295.5 ms even though the raw open code path was identical. The 1,000-task raw Hive open p95 rose from 166.8 to 511.1 ms. The host IO and scheduling variation limits conclusions about storage initialization and general history, including the apparent improvement at 10,000 tasks. The repeat held up for title search. At 10,000 tasks, median dropped from 19.5 to 15.5 ms and p95 dropped from 25.4 to 19.3 ms. [Repeat before](performance/phase08/storage-repeat-before.json), [repeat after](performance/phase08/storage-repeat-after.json)

The focused mutation fixture times the normal service sequence for creating a task, changing its title, moving it to another day, and deleting it. Each cell shows baseline median / p95 → candidate median / p95 in milliseconds. Results vary by volume. [Before](performance/phase08/mutations-before.json), [after](performance/phase08/mutations-after.json)

| Tasks | Create | Edit | Move | Delete |
|---:|---:|---:|---:|---:|
| 100 | 8.5 / 10.1 → 9.0 / 13.4 | 8.9 / 10.2 → 9.6 / 13.4 | 14.9 / 22.4 → 17.3 / 22.8 | 5.7 / 7.7 → 5.8 / 8.7 |
| 1,000 | 18.2 / 21.7 → 18.7 / 22.8 | 19.6 / 25.0 → 19.9 / 25.5 | 31.3 / 38.5 → 31.7 / 44.4 | 12.0 / 15.8 → 12.8 / 19.1 |
| 5,000 | 23.5 / 30.8 → 22.5 / 25.4 | 23.8 / 32.5 → 23.8 / 27.5 | 34.9 / 43.7 → 37.5 / 42.4 | 13.5 / 17.1 → 14.4 / 17.9 |
| 10,000 | 34.1 / 41.4 → 29.5 / 37.3 | 36.6 / 44.0 → 31.7 / 40.9 | 53.6 / 66.1 → 48.4 / 57.5 | 19.9 / 25.2 → 18.4 / 23.0 |

## D. Platform matrix

| Metric | Android | Windows | Web | Build mode and status |
|---|---|---|---|---|
| Launch and first frame | 25 profile launches per condition after 3 warmups on an offline disposable API 37 x86_64 emulator | Full release build requires Visual Studio | First frame and Today readiness benchmark | Android ActivityManager launch timing and browser frame/readiness markers |
| Large-history and search | Existing device fixture | Synthetic `flutter-tester` diagnostics | 100–10,000 task IndexedDB fixture | Web release measurements |
| Frames, dropped frames, and navigation | 501 Flutter frame timing callbacks in the profile Today and task-list scenario | Release profiling pending | 140 measured release navigation transitions in the short run. Frame timings and dropped frames pending. | Candidate UI diagnostics |
| Deployment size | Profile APK and ZIP inventory. Whole installed footprint pending. | Full release size unavailable | Packaging-only output reduced 160.61 MB | Android profile and web release |

The Chrome first-frame signal can occur while storage is opening. Today readiness measures when its Add task control appears in the accessibility tree. A fresh browser context shares an already-running Chrome process. The reload shares the context and IndexedDB. The benchmark disables service workers, HTTP cache, and external requests and records the known offline font fallback. The same baseline build produced fresh-context medians of 4,194, 1,906 and 692 ms as host activity varied. The first paired run recorded slower candidate launches. The reversed repeat under lower host load showed near-baseline fresh and reload times, leaving the overall launch improvement unqualified. [Baseline repeat](performance/phase08/web-launch-baseline-repeat.json)

The release Chrome navigation smoke used a 480 × 820 viewport, 2 warmup cycles, and 35 measured cycles over 61.9 seconds. Median and p95 elapsed times from click to the accessibility marker were 129 / 188 ms for Plan, 130 / 184 ms for Progress, 133 / 166 ms for More, and 129 / 174 ms for Today. Those timings include browser automation and marker waiting. The sampled Chrome processes accounted for 37.57 CPU-seconds, including 30.35 renderer CPU-seconds. [Raw samples](performance/phase08/chrome-navigation-soak.json)

After the longer candidate attempts timed out on accessibility markers, a bounded diagnostic with the revised markers on the exact `develop` release completed 680 of 680 transitions with zero browser errors. Median and p95 were 103 / 159 ms for Plan, 104 / 174 ms for Progress, 113 / 165 ms for More, and 103 / 156 ms for Today. The host paused intermittently and actual elapsed time was 714.5 seconds versus a nominal 304.2-second cycle schedule. This one baseline run leaves the candidate accessibility-marker difference unresolved. [Baseline diagnostic](performance/phase08/chrome-navigation-baseline-diagnostic.json)

The Android startup runs used the same API 37 Pixel 6 AVD with airplane mode on, 4 virtual CPUs and roughly 4 GB of guest RAM. The profile builds disabled cloud sync, and ActivityManager `TotalTime` measured launches with an empty store. The first pair used 25 measured launches per condition after 3 warmups with different host activity between runs. The reversed follow-up used 10 measured launches per condition after 2 warmups, so the nearest-rank p95 is the maximum. Its lower cold median and essentially flat warm median qualify the larger gains from the first pair. Physical-device startup and interaction remain open. [Profile emulator evidence](performance/phase08/android-startup.json)

Both clean x86_64 profile APKs were 266,038,895 bytes. Each contained 124,522,340 bytes of native library payload and the same 6 offline speech files. The first candidate launch trial used an incremental Gradle APK that retained 22,748,582 extra bytes outside its current ZIP payload. A clean packaging pass removed that residue. The candidate’s indexed ZIP content and app library matched across its two packagings.

The candidate Android profile UI workload used 100 tasks and five measured iterations after three warmups. Across 501 frame callbacks, build median/p95 was 1.82/29.09 ms, raster was 23.86/67.41 ms, and total span was 31.36/91.22 ms. Raster exceeded the 16.67 ms reference in 361 callbacks. Today pump median/p95 was 51.25/66.12 ms, task list pump was 78.18/113.17 ms, create was 120.84/138.10 ms, and edit was 95.09/125.27 ms. The single software-rendered emulator capture identifies raster cost in that environment. Physical frame budgets, dropped frames and a matched renderer comparison remain open. [Raw samples](performance/phase08/android-profile-ui.json)

## E. Native AI and speech

| Operation | Model | Before latency | After latency | Memory | Quality verification | Status |
|---|---|---|---|---|---|---|
| Native model load and context, Android NDK Release | Qwen2.5-1.5B-Instruct Q4_K_M | — | 326 ms median, 450 ms p95 | Representative max RSS 1,228,620 KiB | Pinned model SHA-256 verified | Offline x86_64 emulator, eight trials after one warmup. [Raw samples](performance/phase08/android-native-magic.json) |
| Native Rewrite and cancellation, Android NDK Release | Same pinned GGUF | — | Rewrite 9.60 s median, 10.53 s p95. Cancellation 550 ms median, 615 ms p95. | Rewrite max RSS 1,263,216 KiB in the separate resource sample | Every rewrite retained the amount and Friday deadline. A rewrite after cancellation succeeded in the same process. | C ABI diagnostics. The other real Flutter bridge workflows and first-token and throughput measures remain open. |
| Offline decoder, standalone Windows Dart AOT | Multilingual Whisper base int8 | 3.75 s median, 5.84 s p95 | 3.81 s median, 13.90 s p95 | Peak working set 356.55 / 356.50 MiB | 0% normalized word error rate on all 50 decodes of one independently specified synthetic English sentence | Two fresh processes ran the identical decoder body and locked model. The tail varied across runs. [Raw samples](performance/phase08/windows-speech-aot.json) |
| Offline transcription | Multilingual Whisper base int8 | — | 11.57 s median, 15.78 s p95 | — | Identical decoded text across 12 runs of the bundled 6.625-second PCM. The native smoke test also passed. | Windows debug host diagnostic. Recorder latency, word error rate and device resource profiles are unqualified. [Raw samples](performance/phase08/windows-host-diagnostics.json) |

The source review confirmed that Magic Todo performs native inference off the UI isolate and uses scoped model and context lifetime. Offline speech opens the recognizer inside an isolate and frees stream and recognizer handles. Both are initialized on demand. The native Android timing starts a new process per measurement. The rewrite includes loading and context creation. A separate rewrite process used 30.00 seconds of user CPU and 1.17 seconds of system CPU. The Windows AOT diagnostic covers PCM conversion, recognizer setup, decoding and resource cleanup. It uses a fixed 4.085-second 16 kHz mono PCM from local Windows speech synthesis. The two processes consumed 163.98 and 160.47 CPU-seconds including warmups. Recorder lifecycle, multilingual accuracy and comparable pre-change native performance require additional device evidence.

## F. Memory and stability

| Scenario | Initial memory | Peak memory | Final memory | Leak assessment | Status |
|---|---:|---:|---:|---|---|
| Chrome empty-app launches and reloads | — | 68.44 MB baseline, 68.70 MB candidate | — | These are maxima sampled at Today readiness and exclude GPU, native, and whole-process memory. | Startup samples only |
| Chrome release navigation | 36.47 MB | 78.51 MB | 42.04 MB | 112 DOM nodes at start and end after forced GC. Single one-minute run. | Diagnostic only |
| Planned 30-minute Chrome release navigation | — | — | — | Both attempts hit an accessibility marker timeout although the expected tab and content were visible. The corrected retry verified 341 transitions in 164.842 seconds. | Incomplete. [Failure receipt](performance/phase08/chrome-navigation-long-soak-failure.json) |
| Android empty profile process | — | — | PSS 133,370 / 133,614 KiB, RSS 255,728 / 255,572 KiB | One baseline and one candidate sample, about two minutes after each suite. | Diagnostic only |
| Calendar, journal, and large-history session | — | — | — | Pending | Requires device traces and repetition |
| Sync replay and concurrent clients | — | — | — | Correctness exercised by sync tests | Prolonged resource growth pending |
| Repeated inference, recording and lifecycle transitions | — | — | — | Pending | 30–60 minute device soak pending |

## G. Data preservation

| Category | Before | After | Content and identity verification | Data loss | Status |
|---|---|---|---|---|---|
| MongoDB owner task snapshots | 100, 1,000, 5,000, 10,000 per synthetic owner | Same | Exact expected public payloads checked at each sample along with scope and identity | None observed | Passed |
| Legacy MongoDB migration | 100 | 100 | Compare records and IDs after the transaction commit | None observed | Passed |
| Local task history and nested steps | 100 to 10,000 synthetic tasks | Same fixture sizes | Verify restart, edited record values, and representative persisted fields and identities | None observed in exercised cases | Targeted regression |
| Productivity snapshots and journals | Missing, dirty and valid snapshots plus journal-only day | Required snapshots rebuilt | Independently check recovered totals and preservation of the journal and task content | None observed in exercised cases | Targeted regression |
| Android synthetic tasks, checklists and Magic Todo | 1,501 tasks, 1,492 completed, 2 subtasks including 1 nested, 3 Magic Todo records | Same | Exact canonical content digest through in-place upgrades, restarts and the wrong-signer rejection | None observed | [Direct receipt](performance/phase08/android-upgrade-direct.json), [consecutive receipt](performance/phase08/android-upgrade-consecutive.json) |
| Android synthetic journals, Journey and productivity | 2 journals/drafts, 64 Journey records, 62 snapshots, 62 habit/streak records and 1 ranking | Same | Exact canonical content digest | None observed | Passed |
| Android synthetic rewards, instructions and attachments | 2 reward records, 1 instruction, 3 attachments | Same | Exact canonical content digest | None observed | Passed |
| Android synthetic settings, credentials and pending sync | 4 settings records, 1 profile, 1 motto, 2 pending operations, 1 cloud account, 1 unknown legacy record | Same | Exact canonical content digest and secure credential verification | None observed | Passed |
| Wallpapers | 12 | 12 | SHA-256 matches for every packaged wallpaper | None | Passed in web artifacts |
| Historical distributed production APK | Existing release protections | Signed production upgrade evidence required | See the historical APK qualification gate | Unverified | Open release qualification |

## H. Changed files

| Files | Change | Measured benefit | Regression risk and evidence |
|---|---|---|---|
| `lib/services/hive_service.dart`, `lib/screens/task_screen.dart` | Startup snapshot fast path, task-only history and queued sync demand | See storage and sync results | Regression tests for journal-only dates, dirty-marker recovery, task IDs and slow-link sync |
| `backend/main.py`, `backend/test_sync.py` | Direct JSON rendering and legacy conversion fallback | 73.7% lower median at 10,000 tasks per owner | Owner scope, legacy BSON and full payload checks |
| `pubspec.yaml` | Platform-specific speech bundling | 160.61 MB fewer web deployment bytes | Browser bundle and supported-platform asset qualification |
| `tool/performance/android_startup.py`, `android_target.py`, `android_vm_profile.dart`, `model_runs.py`, `test_android_safety.py`, `tool/ci/android_acceptance.sh` | Guard APK identity, transport and profile targeting | Nine Android target safety tests | Disposable-only ADB mutations and package identity tests |
| `tool/performance/task_workload.dart`, `android_test.dart`, `windows_host_test.dart`, `web_release.dart` | Deterministic, isolated storage and UI workload | Four matched volumes plus focused snapshot and mutation captures | Reopen and record-identity checks |
| `tool/performance/backend_snapshot.py`, `windows_speech.py` | Real loopback MongoDB timing and standalone AOT decode reference | Matched backend payloads and 50 exact transcript matches | Temporary data and model verification |
| `tool/ci/web/`, `tool/ci/check_scope.py`, `tool/ci/report_performance.py`, `tool/ci/test_performance_ci.py`, `.github/workflows/checks.yml` | Release browser startup and storage artifacts, CI selection, sample statistics and regression checks | Repeatable and attributable diagnostics | CI timing remains diagnostic on shared runners |
| `test/cloud_sync_test.dart`, `test/hive_upgrade_regression_test.dart` | Reconciliation and persisted-history regressions | Request count and data verification | Exercised through standard Flutter tests |
| `docs/CI.md`, `docs/ANDROID_RELEASE.md` | Benchmark commands and evidence requirements for performance-sensitive promotion | Release evidence uses the exact tested revision | Existing protected production review and APK gates continue to apply |

## I. Test execution

| Suite | Total | Passed | Failed | Skipped | Evidence |
|---|---:|---:|---:|---:|---|
| Flutter host baseline | 408 | 407 | 0 | 1 | Full unit, widget, and storage suite |
| Flutter host candidate | 411 | 410 | 0 | 1 | Full unit, widget, and storage suite. Opt-in native speech passed in its separate run. |
| Focused Flutter history, calendar, productivity and task tests | 33 | 33 | 0 | 0 | Native Hive in disposable test directories |
| Backend and real standalone/replica MongoDB and CI Python tests | 104 | 104 | 0 | 0 | The primary run passed 101 with 3 signing skips. All 3 disposable signing tests passed when rerun with Git Bash and the JDK on PATH. |
| Android benchmark safety | 9 | 9 | 0 | 0 | Mocked device tests, including production and wrong-transport targeting |
| CI scope and comparison guards | 4 | 4 | 0 | 0 | Python unit tests |
| Stock Flutter IndexedDB browser test | 1 suite load | 0 | 1 | 0 | SDK iframe startup timed out before assertions. This is the previously recorded Phase 07 workstation failure. |
| Direct browser IndexedDB recovery | 2 process stages | 2 | 0 | 0 | Corruption rejected and safe retry verified. Reopened browser restored the synthetic task, all nested steps, and its estimate. [Probe output](performance/phase08/chrome-indexeddb-recovery.txt) |
| Chrome release storage fixture | 4 volumes | See Sections B and C | — | — | Fresh IndexedDB databases in isolated browser context |
| Chrome release task mutation fixture | 200 measured sequences | 200 | 0 | 0 | Four volumes with 25 measured sequences each on both revisions. Each sequence verified the moved record and deleted ID. Reopened stores retained the fixture inventory. |
| Chrome release navigation | 140 | 140 | 0 | 0 | All four destination markers reached on every measured cycle, with zero observed page errors. [Raw samples](performance/phase08/chrome-navigation-soak.json) |
| Chrome baseline navigation diagnostic | 680 | 680 | 0 | 0 | Exact `develop` release with revised accessibility markers. [Raw samples](performance/phase08/chrome-navigation-baseline-diagnostic.json) |
| Long Chrome release navigation | 2 attempts | 0 complete | 2 | 0 | More marker timed out in the first run. The revised runner later timed out on Progress. Both screenshots showed the expected content. [Failure receipt](performance/phase08/chrome-navigation-long-soak-failure.json) |
| Android isolated profile launches | 140 measured | 140 | 0 | 0 | Baseline and candidate cold and warm launches plus the reversed repeat. [Raw samples](performance/phase08/android-startup.json) |
| Android profile Today and task-list workload | 1 selected scenario | 1 | 0 | — | Five measured UI operations per metric after three warmups. Profile boot and input on the isolated offline emulator. [Raw samples](performance/phase08/android-profile-ui.json) |
| Android synthetic direct-offline A→C upgrade | 4 cold-launch checks | 4 | 0 | 0 | Same installation, new disposable signer, schema 4→5, full persisted content digest and secure credential checks. [Receipt](performance/phase08/android-upgrade-direct.json) |
| Android synthetic consecutive A→B→C and wrong-signer rejection | 8 cold-launch checks plus one rejection | 9 | 0 | 0 | Counts, digest and secure credential verified through all stages and after the wrong signer was rejected. [Receipt](performance/phase08/android-upgrade-consecutive.json) |
| Windows synthetic Hive and offline speech diagnostics | 6 | 6 | 0 | 0 | Four storage fixture volumes, speech benchmark, and native smoke. [Raw samples](performance/phase08/windows-host-diagnostics.json) |
| Windows AOT offline speech decoder | 50 measured calls | 50 reference matches | 0 | 0 | Same decoder source and verified model at the baseline and candidate. [Raw samples](performance/phase08/windows-speech-aot.json) |
| Android native Qwen release diagnostics | 22 checks | 22 | 0 | 0 | Eight loads, eight rewrites, five cancellations and same-process recovery. The separate Flutter fixture acceptance and lifecycle run passed 19 tests. [Raw samples](performance/phase08/android-native-magic.json) |
| Flutter scoped analysis and changed-file format | 2 commands | 2 | 0 | 0 | `flutter analyze --no-pub lib test integration_test tool` and the Dart formatter passed. A workspace-wide scan picked up stale generated sources in `ci-results`. |
| Full Android feature acceptance, Windows release smoke, remaining native Flutter bridge workflows and signed historical APK | — | — | — | — | Qualification pending |

## J. Previous phase protection

| Area | Previous verified rating or assessment | Current verified rating | Regression assessment |
|---|---|---|---|
| Data integrity | 8/10 local [Phase 01](DATA_INTEGRITY_PHASE_01.md) | No new rating | Verified tested storage, migration and sync records |
| Security | 8/10 repository [Phase 02](SECURITY_PHASE_02.md) | No new rating | Existing owner and token authorization tests passed |
| Backward compatibility | 7/10 cited in [Phase 04](PHASE_04_FUNCTIONAL_CORRECTNESS.md) | No new rating | Existing package ID, schemas and signing workflow retained. Historical signed APK remains open. |
| Functional correctness | 7/10 local in [Phase 02](SECURITY_PHASE_02.md) | No new rating | Host regression and deterministic history checks |
| Error handling | Brief baseline 6/10 and target unverified in [Phase 05](PHASE_05_ERROR_HANDLING.md) | No new rating | Storage recovery and synchronization handling exercised |
| Feature completeness | Brief baseline 7/10 and target unverified in [Phase 06](PHASE_06_FEATURE_COMPLETENESS.md) | No new rating | Host and release browser fixture coverage |
| Code quality | Target unverified in [Phase 07](PHASE_07_CODE_QUALITY.md) | No new rating | Incremental changes to existing ownership and APIs |

## K. Evaluation and PR summary

| Area | Previous rating | Target | Verified new rating | Reason |
|---|---:|---:|---|---|
| Performance | 5/10 | 8+/10 | Withheld | Host evidence covers specific material improvements. Physical-device startup, frames, memory, offline AI and speech and sustained load remain open. |

The changes address unsafe Android targeting, avoid unnecessary history work, reduce duplicate queued snapshot fetches, accelerate owner-scoped snapshot payload rendering, and reduce the web deployment size. Ready for code review. Before merging, require green platform CI for the candidate. Production reviewers should require attached before-and-after evidence for the changed performance-sensitive paths, collected on the same hardware, SDK, build mode and fixture. Review the raw p95 samples and preserve the existing historical APK and production signing requirements. A passing compile or a shared-runner timing artifact does not qualify the physical-device release.

### Reproduction and budgets

Build both source revisions with the same local Flutter version and locked dependencies. Use `flutter build web --release --no-web-resources-cdn --output <path>` for full-app Chrome launches. Install the locked browser driver with `npm ci --prefix tool/ci/web --ignore-scripts`. Set `MOMENTUM_WEB_BUILD`, `MOMENTUM_WEB_TRIALS=10`, `MOMENTUM_WEB_WARMUPS=2`, `MOMENTUM_BUILD_COMMIT`, `FLUTTER_VERSION` and `DART_VERSION`, then run `node tool/ci/web/smoke.mjs`. Set `MOMENTUM_SOURCE_STATE=working-tree` for an uncommitted candidate.

Set `MOMENTUM_WEB_NAVIGATION_SOAK=1` to run the release navigation sample with the same Chrome command. The default is 35 measured cycles after 2 warmups. Use `MOMENTUM_SOAK_CYCLES` and `MOMENTUM_SOAK_PERIOD_MS` to set duration and cadence.

Build the release storage fixture with `flutter build web --release --no-web-resources-cdn --target tool/performance/web_release.dart` and the `MOMENTUM_PERF_COMMIT`, `MOMENTUM_PERF_FLUTTER_VERSION`, and `MOMENTUM_PERF_DART_VERSION` Dart defines. Run `node tool/ci/web/storage_performance.mjs build/web <new-json-output>` in a fresh browser context. To measure just the snapshot readiness check on an open store, add `--dart-define=MOMENTUM_PERF_SNAPSHOT_ONLY=true` to both builds. For the task mutation sequence, set `--dart-define=MOMENTUM_PERF_MUTATIONS_ONLY=true` on both builds. When staging the benchmark harness onto `develop`, call `getAllTasksByDate()` in its title search and add `!storage.isDailyJournalTask(task)` to the title-matching predicate. This preserves the baseline search path and the same expected query.

Run `python tool/performance/backend_snapshot.py --mongod <mongod-path> --label <label> --output <path>` from the backend test Python environment. The harness starts its own loopback-only MongoDB with a temporary database directory. It never requires an existing service URI.

On Windows, run `python tool/performance/windows_speech.py --dart <flutter-sdk>/bin/cache/dart-sdk/bin/dart.exe --base 76e359e5df6ac357a56888c2c1da658913d5e13c --output <new-json-output>` for the standalone decoder check. The harness verifies the decoder and model, synthesizes the fixed sentence locally and reports the normalized transcript and resource samples.

Build the isolated Android artifact with `flutter build apk --profile --flavor safe`. Run `python tool/performance/android_startup.py SERIAL --disposable --apk build/app/outputs/flutter-apk/app-safe-profile.apk --aapt AAPT --commit SHA --network offline --trials 25 --warmups 3` only on a fresh disposable target. The runner validates the APK and target before installation and leaves the isolated profile package installed on that target. Its `ActivityManager TotalTime` times Android launches. Capture UI readiness and frame timing separately with the profile integration workload.

For the standalone offline native baseline, build `tool/performance/android_model.cpp` with the pinned `native/magic_todo` runtime in NDK Release mode and stage it with the pinned GGUF and rewrite fixture under `/data/local/tmp/magic_perf` on a verified disposable Android target. `python tool/performance/model_runs.py --trials 8 android SERIAL --disposable` runs the load and rewrite checks. [Runtime and model identities](performance/phase08/android-native-magic.json)

Shared CI runners archive raw samples and validate fixture execution. Android release preflight requires the synthetic performance job to pass. For a dedicated comparable host run, `report_performance.py LOG --commit SHA --sdk SDK_JSON --baseline MATCHING_REPORT` flags a metric when both median and p95 exceed the previous value by more than 50% and 500 microseconds. Use `flutter --version --machine` for the SDK JSON. For physical-device review, use the device refresh-rate budget for frame timing, verify no lost records, and require repeatable improvements on the same device under the same network and power conditions.
