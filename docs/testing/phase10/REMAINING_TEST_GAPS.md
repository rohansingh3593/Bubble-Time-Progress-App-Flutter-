# Remaining Phase 10 test gaps

The test coverage target of 9.5/10 remains open. Passing local suites provide evidence for their stated platforms and fixtures. The following work is required for wider production qualification.

| Test or capability | Platform | Status and reason | Risk | Required verification |
| --- | --- | --- | --- | --- |
| Native voice case in the default host suite | Windows Flutter host | One expected opt-in skip. The same case passed in the explicit native and workload run. | Device microphones and permissions differ from a fixed PCM fixture | Run the Android lifecycle and physical-device paths |
| Three signing cases in the backend baseline | Windows | Skipped because Git Bash was absent from `PATH`. All passed after providing Bash and JDK. | Local key-tool coverage can be missed | Retain the zero-skip gate on the hosted runner |
| Stock IndexedDB migration test loader | Web | Flutter test loader timed out twice before a case executed. A direct Chrome recovery fixture passed four cases, including complete nested task restoration and corrupt-backup rejection. | Remaining Flutter-driven startup and interrupted migration paths | Complete the stock migration harness on the pinned hosted SDK |
| Windows device build and task journey | Windows | Incompatible or missing Visual Studio build toolchain | Installed runner, plugin resources and desktop persistence | Execute the hosted Windows release and Journey job |
| Flutter native Magic Todo bridge | Windows and Android | Standalone Android C ABI initialization and three real rewrites passed with the pinned GGUF. Flutter bridge execution remains pending. | Bridge initialization, cancellation and hardware-dependent inference | Run the pinned Windows GGUF/bridge job and Android Flutter device fallback cases |
| Android interrupted upgrade recovery | Android | Offline A → C and consecutive A → B → C passed on API 37 with 1,501 tasks and pending sync records. The wrong-signer APK was rejected. | Process termination at a migration write boundary | Extend the synthetic matrix with interrupted-upgrade fixtures |
| Historical signed APK upgrade | Android | Requires distributed historical APKs and the reviewed exact signed candidate | Production app data loss on upgrade | Keep the historical release receipt gate open until candidate-specific evidence exists |
| Flutter-to-FastAPI sync across device platforms | Android, Windows and Web | Native Flutter host clients passed live offline conflict resolution through FastAPI with MongoDB. Physical clients and browser sync remain pending. | Cross-platform reconnect behavior and real network interruptions | Exercise the live flow with Android and browser clients and a verified staging deployment |
| Golden comparator and assistive-technology runs | All | Release audit captures and widget semantics exist. Automated golden comparison and screen-reader parity remain unavailable. | Visual drift and platform-specific focus or announcements | Establish reviewed images on a pinned font/rendering setup and exercise TalkBack, Narrator and browser accessibility |
| Hosted jobs and full candidate release eligibility | Hosted and production | Workflow lint and local gates exercised. Hosted candidate jobs and production permissions are pending. | Hosted toolchain and environment differences | Require successful checks and approved production evidence for the exact candidate |
| Coverage targets beyond the measured backend | Flutter host and platforms | Aggregate targets and several critical lines and branches remain open | Untested fallback, recovery and complex UI paths | Use the ranked remaining branches and full source inventories to select follow-up tests |

## Platform matrix

| Capability | Android | Windows | Web |
| --- | --- | --- | --- |
| Startup and navigation | Isolated Journey startup and task/Plan navigation passed. Full acceptance pending. | Host widgets passed. Release runner awaits build tools. | Compiled Chrome release audit passed |
| Tasks, persistence and appearance | Task lifecycle, milestone and Hive reopen passed on fresh API 37 emulator. Device appearance coverage pending. | Host widgets and Hive reload fixtures | Chrome audit used a fresh IndexedDB context for task capture, journal replay and theme changes |
| Native AI | Standalone offline GGUF replay passed. Flutter bridge acceptance pending. | Real GGUF/Flutter bridge job pending | Browser fallback contract is covered on the host. Native inference is unavailable. |
| Offline speech | Permission and device run pending | Real fixed PCM audio decoded on Windows | Offline native speech is unavailable. Typed commands have host coverage. |
| Cloud sync | Platform connection pending | Two native Flutter test clients passed against live FastAPI and MongoDB | Full browser sync remains open |
| Storage upgrades and recovery | Synthetic offline A → C, consecutive A → B → C and wrong-signer rejection passed. Historical production receipt pending. | Host Hive migration and recovery fixtures passed | Direct IndexedDB recovery passed. The stock Flutter browser runner failed to load. |

## Follow-up order

1. Qualify the stock IndexedDB test runner and exercise interrupted Android upgrades with pending cloud changes.
2. Run candidate and platform checks, with separate real native and historical-upgrade evidence.
3. Extend the verified two-client Flutter/FastAPI flow to devices and the browser, with controlled disconnects and durable owner-scoped assertions.
4. Extend acceptance coverage for recurring tasks, Focus lifecycle, habit streaks, reward redemption and goal funding across actual platform runs.
5. Add stable golden comparisons, assistive-technology verification, and matched-host startup, memory and native inference performance comparisons.
