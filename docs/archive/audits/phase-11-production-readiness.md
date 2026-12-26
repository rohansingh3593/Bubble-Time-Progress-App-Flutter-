# Phase 11 production readiness

> Historical reference. Backend procedures and cloud-sync results describe the
> code preserved on `feature/future-backend`. See [current architecture](../../architecture.md)
> and [repository checks](../../development/ci.md) for the local-only branch.

## A. Executive summary

**NO-GO.** The brief's starting assessment was **5/10**. This review assesses production readiness at **6.5/10**, below the **9+/10** target. The candidate pipeline now requires source-linked evidence for historical upgrades, staging, physical devices, performance and recovery. The backend adds gated production startup and privacy-filtered operational signals, and a disposable MongoDB restore preserved seeded records and account boundaries.

The remote `develop` baseline is `921e99f788156a6fd5561c38a9256ac68371981c`. Remote `main` is `dbc641f1b45147893ed226637e8d066f55cc2bab`. Both refs were checked through GitHub and matched their local tracking refs. The implementation is in the working tree of `feature/production_readiness`. There is no staged production candidate SHA. The NO-GO applies to the identified baseline and to promotion of the working-tree changes until a reviewed, signed candidate is qualified.

GitHub reported no visible releases, tags or `android-release-ledger` ref. Owner-supplied distributed APKs and an authorized signer check remain necessary. The live `main` and `develop` branches are unprotected. The `Production` environment lacks a reviewer rule, lists no allowed deployment branch and allows administrator bypass. The audit also found the legacy `verify-signing.yml` active. No production publication, deployment, credential rotation, repository setting change, or merge into `main` was performed. [Develop evidence](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/50872395424)

## B. Findings and resolution

| ID | Finding | Severity | Production impact | Files and resolution | Verification and status |
|---|---|---|---|---|---|
| P11-F01 | Genuine supported APKs and original signer unavailable for qualification | Critical | Upgrade compatibility and preservation are unknown | `tool/ci/historical_android_upgrade.py`, `docs/STORAGE_UPGRADE_AND_ROLLBACK.md` collect installed package/signer metadata, installation continuity, canonical fixture hashes, and candidate-bound scenario receipts | Synthetic validator tests pass. Genuine upgrade and signing gates blocked |
| P11-F02 | Required live repository, ledger and environment protections absent | Critical | Owner approval, ledger authority and exact-commit review cannot be established | `tool/ci/check_android_release_eligibility.py` refuses protected release operations when required controls cannot be verified | Read-only GitHub API confirmed the live gaps. Owner configuration pending |
| P11-F03 | Baseline promotion verifies historical claims but has no authenticated link to an originating successful build or other mandatory evidence | High | APK may pass artifact checks while release requirements are incomplete | `.github/workflows/production-release.yml`, `tool/ci/production_release.py`, `.github/workflows/release-evidence.yml`, and `tool/ci/release_evidence.py` link the staged candidate, workflow attempt, archived gate evidence, and separate promotion approval | Negative and positive local tests cover the policy. Protected staging and promotion remain pending |
| P11-F04 | Default branch has no canonical production release workflow and legacy signing remains active | High | The release process is not ready to be enabled | `docs/ANDROID_RELEASE.md` records exact protected cutover and credential names. Current signing verification retains the trust baseline and blocks debug credentials | `git diff --name-status main develop` shows release workflows and signing tooling added in `develop`. Owner cutover pending |
| P11-F05 | Merge pushes can skip the Android, Windows, Web and native acceptance jobs | High | Merge state can ship without full platform regression | `.github/workflows/checks.yml`, `tool/ci/check_scope.py` require full matrix on `develop`, `main`, and explicit release qualification | Baseline hosted run skipped five optional jobs. Local scope tests verify full matrix after change. Hosted rerun pending |
| P11-F06 | Process liveness could pass when MongoDB was unusable. Deployment could start with unsupported sync configuration | High | Health probes can route traffic to an unhealthy backend, or sync fan-out can diverge across workers | `backend/serve.py`, `backend/main.py`, `backend/database.py`, `backend/health.py` add a single-worker launcher, startup guards, and bounded readiness | Disposable MongoDB and ASGI verification passed. Staging ingress and production credentials pending |
| P11-F07 | Operational signals lacked consistent HTTP, socket and app runtime diagnostics | High | Operators cannot distinguish latency, database errors, socket failures, or native failures reliably | `backend/request_errors.py`, `backend/websocket_manager.py`, `lib/main.dart`, `lib/services/recovery_diagnostics.dart`, `lib/services/magic_local_model_native.dart`, and monitoring runbook | Controlled local failure and privacy tests. Provider alert delivery and crash-free rate pending |
| P11-F08 | Backup policy had no recently exercised backend restore with logical comparisons | High | Recoverability and sync ownership could not be established | `tool/ci/mongo_recovery_drill.py` recovers an isolated snapshot and verifies task hashes, indexes, migration state and owner isolation | Disposable drill passed. Provider backup, observed RPO and operational RTO pending |
| P11-F09 | Native OSV response validation was permissive and backend SBOM absent | Medium | A malformed audit result could pass and release dependency inventory was harder to verify | `.github/workflows/checks.yml` rejects malformed native OSV responses and emits a runtime Python CycloneDX artifact | Baseline hosted scanner job passed. Changed scanner and SBOM steps need a hosted run |

## C. Implementation and baseline review

| Task | Original behavior | Improved behavior | Verification |
|---|---|---|---|
| Release, signing and versioning | `develop` had a branch-scoped reservation ledger, required historical JSON, and certificate checks. Local development had its own version | Retains durable compare-and-set reservations and consumed codes. Archives the signed APK and source/input provenance. Promotion depends on the original successful stage attempt, approver evidence, and the exact artifact digests | Release tooling tests. Both repository refs and live workflow states inspected |
| Storage and upgrade | Existing Hive schema and adapters, guarded migrations, IndexedDB/native backups and synthetic APK acceptance | Preserves the existing schemas and adds a path to compare complete synthetic data seeded into genuine distributed binaries | Existing Flutter regressions, historical collector tests, and disposable recovery. Actual APK paths blocked |
| CI | PR, branch, synthetic Android and manual preflight workflows. Full runs were event/scoped | Uses the common repository checks for qualification, requires full platform scope at merge, and provides a read-only evidence intake workflow | Exact baseline hosted run, scope tests, local workflow reference checks |
| Backend deployment | FastAPI REST/WSS, MongoDB ownership/revisions, in-process socket fan-out | Production launcher validates config and enforces one worker, adds readiness separate from process liveness and gated structured diagnostics | Existing API/recovery tests plus new operational cases and an isolated restore drill |
| Operations | Prior phases supplied migration, backup and device procedures | Shipping and incident checklists bind signer, staging, physical, alert, performance and restore evidence to the candidate | [Release checklist](../../operations/production-release-checklist.md) and [known limitations](phase-11-release-limitations.md) |

### Version history and genuine APK inventory

The GitHub releases and tags endpoints returned empty arrays. Fetching `production/android-ledger.json` at `android-release-ledger` returned `404` with `No commit found for the ref`. The tracked history did not supply an APK. The published records could be held outside GitHub, so historical names, codes, signing fingerprints and checksums remain unknown.

| Version name | Version code | Git commit | APK SHA-256 | Signing fingerprint | Release status |
|---|---:|---|---|---|---|
| Unknown | Unknown | Unknown | Unknown | Unknown | No verified distributed records or ledger reservation |

| APK version | Version code | Application ID | Signing fingerprint | SHA-256 | Provenance |
|---|---:|---|---|---|---|
| Unknown | Unknown | Unknown | Unknown | Unknown | No genuine artifact available for inspection |
| `1.0.1-dev` | 2 | `com.example.momentum.dev` | QA only | Excluded | Local debug output inspected with `aapt` and `apksigner` |
| `1.0.1-profile` | 2 | `com.example.momentum.profile` | QA only | Excluded | Local profile output inspected with `aapt` and `apksigner` |
| `0.0.102` | 102 | `com.example.momentum.upgrade` | QA only | Excluded | Local synthetic upgrade output inspected with `aapt` and `apksigner` |

## D. Test execution

The read-only baseline commands included `git rev-parse HEAD develop main origin/develop origin/main`, `git diff --name-status main develop -- .github/workflows tool/ci docs/ANDROID_RELEASE.md android/app/build.gradle.kts backend/Dockerfile`, and `git log --all -- '*.apk'`. The hosted baseline for the exact `develop` commit ran repository workflow validation, Flutter analysis and host tests, backend and recovery tests, PowerShell, security and Windows workload diagnostics. Android acceptance, Chrome and Windows release startup, Windows native runtime, and temporary signing preflight were skipped by scope. [Hosted baseline jobs and artifacts](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/50872395424)

| Test suite | Executed | Passed | Failed | Skipped | Evidence |
|---|---:|---:|---:|---:|---|
| Flutter hosted baseline | 439 | 438 | 0 | 1 | `flutter test --no-pub --concurrency=2 --coverage --branch-coverage --machine`, exit `0` on the pinned hosted SDK. [Hosted exact-commit run](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/50872395424) |
| Flutter final host regression and coverage | 440 | 439 | 0 | 1 | Cached Flutter launcher `test --no-pub --concurrency=3 --coverage --branch-coverage --reporter expanded --file-reporter=json:ci-results/phase11/flutter-final.jsonl`, exit `0`. The opt-in native speech case is counted as skipped in this suite |
| Windows native speech fixture | 1 | 1 | 0 | 0 | Cached Flutter launcher `test --no-pub --dart-define=RUN_NATIVE_VOICE_TEST=true --reporter expanded --file-reporter=json:ci-results/phase11/windows-native-voice.jsonl test/offline_voice_native_test.dart`, exit `0`. Local native DLLs and bundled PCM were used |
| Dart analysis and formatting | 2 gates | 2 gates | 0 | 0 | `dart analyze` in a clean copy of the repository-visible Dart source, analyzer configuration and asset directories exited `0`. `dart analyze lib`, targeted analysis of the changed app and test files, and `python tool/ci/check_dart_format.py` with `dart.exe` on `PATH` also exited `0`. The root workspace scan reported 1,402 diagnostics while traversing ignored archives and local fixtures, which remain available in place |
| Baseline backend disposable standalone and replica | 81 | 81 | 0 | 0 | `.venv_backend/Scripts/python.exe -m pytest -q backend`, exit `0`, loopback MongoDB 9.0.9, 14 subtests |
| Baseline backend and recovery coverage | 84 | 84 | 0 | 0 | Same backend and recovery pytest selection as the final run, under pinned coverage.py 7.13.1, in a `git archive origin/develop` checkout. Exit `0`, 14 subtests. Reports in `ci-results/phase11/backend-baseline.xml` and `ci-results/phase11/backend-baseline-coverage.json` |
| Backend and recovery after implementation | 98 | 98 | 0 | 0 | `.venv_backend/Scripts/python.exe -m pytest -q backend tools/data_recovery/test_recover.py --junitxml=ci-results/phase11/backend.xml`, exit `0`, disposable standalone and replica, 14 subtests |
| Live Flutter → FastAPI → MongoDB sync | 1 | 1 | 0 | 0 | `.venv_backend/Scripts/python.exe tool/ci/live_sync.py --flutter-sdk 'C:/development/flutter' --mongod 'C:/Program Files/MongoDB/Server/9.0/bin/mongod.exe' --results-dir ci-results/phase11/live-sync-direct`, exit `0`. The default Windows shell launcher timed out, and the direct SDK option completed the same test |
| MongoDB restore drill | 1 | 1 | 0 | 0 | `.venv_backend/Scripts/python.exe tool/ci/mongo_recovery_drill.py --mongod 'C:/Program Files/MongoDB/Server/9.0/bin/mongod.exe' --output ci-results/phase11/mongo-recovery.json`, exit `0`. [Sanitized receipt](../../testing/phase11/mongo-recovery.json) |
| Historical receipt and collector | 13 | 13 | 0 | 0 | `python -m unittest discover -s tool/ci -p 'test_*upgrade*.py' -v`, exit `0`. Fixture inputs are synthetic |
| Release and performance tooling | 84 | 84 | 0 | 0 | `.venv_backend/Scripts/python.exe -m pytest -q tool/ci tool/performance --junitxml=ci-results/phase11/release-tooling-final.xml`, exit `0`, 90 subtests. Includes 29 release tests, 4 signing integration tests with disposable keys, and 4 evidence-intake tests |
| PowerShell guards | 3 suites | 3 suites | 0 | 0 | `.\tool\ci\test_powershell.ps1`, exit `0`, synthetic Android transport, filesystem cleanup and launch guards |
| Web release build | 1 | 1 | 0 | 0 | Cached Flutter launcher `build web --no-pub --release --no-web-resources-cdn --output build/phase11-web`, exit `0`. JavaScript release built. The Wasm dry run reported upstream `sherpa_onnx` interop compatibility warnings |
| Web release startup in Chrome | 6 launches | 6 launches | 0 | 0 | `node tool/ci/web/smoke.mjs` with the `build/phase11-web` output, three isolated contexts and their reloads, one warmup and external traffic blocked. Receipt `ci-results/phase11/web-smoke-final.json` records Chrome 159, Windows x64, and working-tree provenance |
| IndexedDB controlled Chrome recovery | 4 | 4 | 0 | 0 | `python tool/ci/web/indexeddb_recovery.py`, exit `0`. Verified backup reuse, complete restore, corruption rejection and the missing-active-database guard |
| Windows release build | 1 | 0 | 1 | 0 | Cached Flutter launcher `build windows --no-pub --release`, exit `1`. The machine lacks a suitable Visual Studio toolchain |
| Backend runtime SBOM generation | 1 | 1 | 0 | 0 | `uvx --python 3.12 --from cyclonedx-bom@7.4.0 cyclonedx-py requirements backend/requirements.txt --output-reproducible --spec-version 1.6 --output-format JSON --output-file ci-results/phase11/backend-runtime.cdx.json`, exit `0` |
| Genuine historical upgrade and production signing | 0 | 0 | 0 | All | APK archive and authorized signer/candidate unavailable |
| Physical-device, staging, and live alert/restore qualifications | 0 | 0 | 0 | All | Authorized QA devices and deployed services unavailable |

The exact hosted `develop` baseline had 87.90% Flutter line coverage, 74.82% Flutter branch coverage, 95.51% backend line coverage and 91.74% backend branch coverage. The local Flutter 3.50.2 final run measured 17,876/20,338 lines (87.89%) and 4,770/6,381 branches (74.75%). Both host floors and both Magic Todo scoped floors passed. `python tool/check_magic_todo_coverage.py ci-results/phase11/flutter-final.lcov.info --minimum-app-line 87 --minimum-app-branch 74 --json ci-results/phase11/flutter-final-coverage.json` exited `0`. The initial local runs overlapped edits and the stable-source final run supersedes those results.

A local `develop` archive measured 95.65% backend lines and 92.17% branches with pinned coverage.py 7.13.1 and disposable MongoDB. The same local setup measured 755/787 lines (95.93%) and 231/252 branches (91.67%) for Phase 11. The branch percentage decreased by 0.50 points while the covered destinations increased from 212 to 231. The configured floors of 94% and 91% passed. `python tool/ci/check_test_results.py junit ci-results/phase11/backend.xml --backend-coverage ci-results/phase11/backend-coverage.json` exited `0`. [Phase 10 coverage denominators](../../testing/phase10/COVERAGE_COMPARISON.md)

The hosted baseline reports contained zero Gitleaks findings and zero Python, Dart, Web, llama.cpp or Gradle advisories in the scanners' scope. Current `pip-audit` 2.10.1 runs using `--require-hashes` on `backend/requirements.txt` and `backend/requirements-ci.txt` each exited `0` with zero known vulnerabilities across 19 runtime and 29 test dependencies. The current `actionlint` 1.7.12 and pinned Ruff and Bandit checks exited `0`. Gitleaks 8.30.1 reported zero findings across 385 reachable commits and in the scanned change set. The runtime CycloneDX 1.6 file lists 19 components. [Archived baseline test and security artifacts](https://github.com/rohansingh3593/Bubble-Time-Progress-App-Flutter-/actions/runs/50872395424)

The baseline synthetic Windows benchmark recorded 49 metrics. At 10,000 records, the host task history read median was 86.393 ms and p95 was 88.799 ms. The current offline Chrome release smoke recorded a median of 2,593.1 ms and p95 of 2,714.8 ms to reach usable Today controls in three fresh contexts. These are bounded workloads and separate environments. Production performance acceptance requires paired release-mode evidence on representative devices.

## E. Historical upgrade matrix

| Source APK | Candidate | Signing match | Data preserved | Sync verified | Result |
|---|---|---|---|---|---|
| Genuine oldest supported, previous, and each intermediate release | No production candidate staged | Unknown | Unknown | Unknown | Blocked. Owner archives required |
| Genuine consecutive and skipped upgrades, offline, pending sync, legacy data, recovery and insufficient storage | No production candidate staged | Unknown | Unknown | Unknown | Blocked. Exact staged bytes, isolated environments and full data comparisons required |
| Genuine source with isolated incompatible-package and wrong-signer controls | No production candidate staged | Unknown | Unknown | Unknown | Blocked. Disposable matrix required |
| Synthetic A → B → C and A → C | Phase 08 QA artifacts | Disposable QA identity | Tested on the prior synthetic fixture | Prior fixture scope only | Prior synthetic evidence. The Phase 11 collector unit tests passed. [Prior matrix](../../performance/phase08/README.md) |

## F. Candidate metadata

| Property | Verified value |
|---|---|
| Source commit SHA | Develop baseline `921e99f788156a6fd5561c38a9256ac68371981c`. No staged candidate |
| Version name and code | Unreserved |
| Application ID | `com.example.momentum` is the configured release ID. Historical identity unknown |
| APK SHA-256 and signing certificate SHA-256 | No verified production candidate or trusted baseline available |
| Build workflow run | No protected candidate run. Baseline regression run `50872395424` |
| Regression result | Baseline host and covered hosted jobs passed. Candidate regression required |
| Historical upgrade result | Blocked |
| Release approval status | NO-GO. No owner approval recorded |

## G. Monitoring and recovery

Local app logs redact error messages, private content and local paths. The backend exposes separate readiness and liveness probes, optionally records operation and latency with a correlation ID, and reports socket counts and readiness transitions. The controlled tests exercised configured failure paths, including database initialization and readiness failures. The disposable MongoDB drill restored six synthetic tasks and verified canonical BSON, indexes, migration binding and two authorized account snapshots. A post-snapshot write was absent as expected. The restore took 3.59 seconds in that exercise. Provider backups, encryption, retention, restore authorization and external alert delivery remain unverified. The runbooks set proposed objectives and use a higher-code Android recovery release carrying compatible data support. Monitoring (archived on `feature/future-backend`) · [Recovery](../../operations/disaster-recovery.md)

## H. Previous phase regression assessment

| Phase | Quality area | Regression result | Evidence | Status |
|---|---|---|---|---|
| 01 | Data integrity | Host Hive and disposable MongoDB scenarios verified | [Prior Phase 01 scope](phase-01-data-integrity.md) | Partial. Genuine upgrades pending |
| 02 | Security | Owner-scoped API and authorized socket tests, protected signing-tool regressions and baseline hosted security pass | [Phase 02](phase-02-security.md) | Partial. Live controls fail audit |
| 03 | Backward compatibility | Synthetic receipt, legacy storage and backend contracts exercised | [Phase 03](phase-03-backward-compatibility.md) | Fail. No genuine APK evidence |
| 04 | Functional correctness | Flutter host and backend regressions exercised | [Phase 04](phase-04-functional-correctness.md) | Partial. Candidate journeys pending |
| 05 | Error handling | Local Hive, IndexedDB and MongoDB failure paths exercised | [Phase 05](phase-05-error-handling.md) | Partial. Physical device and alert delivery pending |
| 06 | Feature completeness | Existing features covered by host suites and prior platform records | [Phase 06](phase-06-feature-completeness.md) | Partial. Release-mode and native hardware matrix pending |
| 07 | Code quality | Baseline CI analysis, runtime-configuration review and targeted policy tests | [Phase 07](phase-07-code-quality.md) | Partial. Changed hosted pipeline unexecuted |
| 08 | Performance | Prior profile samples and matching-configuration comparator reviewed. Hosted baseline Windows diagnostics passed | [Phase 08](../../performance/phase08/README.md) | Partial. Candidate device budgets pending |
| 09 | UI/UX | Host appearance, wallpaper and navigation regressions exercised. Phase 11 makes no visual design changes | [Phase 09](../../ui_ux/phase09/UI_UX_PHASE_09.md) | Partial. Physical accessibility sampling pending |
| 10 | Test coverage | Report checks, branch floors, and host regression run preserved | [Phase 10](../../testing/phase10/TEST_COVERAGE_PHASE_10.md) | Partial. Fleet coverage and targets remain open |

## I. Quality reassessment

Scores are engineering assessments of the evidence above. A partial status records a useful verified scope with outstanding requirements.

| Evaluation area | Previous | Current | Target | Evidence, improvement and limit | Status |
|---|---:|---:|---:|---|---|
| Data integrity | 8/10 | 8.5/10 | 9+/10 | Added actual disposable backend restore receipt. Genuine APK data continuity pending | Partial |
| Security | 8/10 | 8/10 | 9+/10 | Stronger workflow and privacy controls. Live GitHub protection and verified signer pending | Partial |
| Backward compatibility | 7/10 provisional | 7/10 | 9+/10 | Existing schema and legacy protocol tests exercised. Genuine lineage and upgrade gates unverified | Fail |
| Functional correctness | 7/10 | 8/10 | 9+/10 | Host journeys and real MongoDB regressions confirm broader behavior. Signed APK journeys pending | Partial |
| Error handling | 6/10 baseline | 8/10 | 8.5+/10 | Bounded readiness and typed safe diagnostics plus isolated restore. Device failure injection and on-call alert pending | Partial |
| Feature completeness | 7/10 baseline | 8/10 | 9+/10 | Existing cross-platform capabilities and host regression evidence. Physical native and sync features need qualification | Partial |
| Code quality | 7/10 baseline | 8/10 | 8.5+/10 | Reused existing release ledger, validators and backend boundaries. Hosted workflow validation at changed commit pending | Partial |
| Performance | 5/10 baseline | 7/10 | 8+/10 | Phase 08 improvements and Windows baseline diagnostics. Current release-mode device samples and staging load pending | Partial |
| UI/UX functionality | 8.23/10 sampled | 8.23/10 sampled | 8.5+/10 | Existing navigation and appearance regressions exercised. Physical and assistive-technology sampling pending | Partial |
| Test coverage | 8/10 baseline | 8.5/10 | 9.5+/10 | Added release, history and operational policy coverage. Prior Flutter percentages below coverage targets | Partial |
| Production readiness | 5/10 | **6.5/10** | 9+/10 | Repository gates and disposable recovery improved. Live protections, original APK signing, staging and physical acceptance remain mandatory | Fail |

## J. Release recommendation

**NO-GO** for production. The reviewed baseline SHA is `921e99f788156a6fd5561c38a9256ac68371981c`. A candidate SHA can be recorded after the owner enables protected staging and supplies the verified distribution baseline. Complete all mandatory rows in the [release checklist](../../operations/production-release-checklist.md) before seeking explicit publication or deployment approval.
