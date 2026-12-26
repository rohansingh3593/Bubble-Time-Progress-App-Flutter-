# Repository checks

Pull requests always run workflow validation, Flutter analysis and adapter generation, Flutter host tests, local Python tooling and recovery tests, PowerShell guards, and security checks. Android, Windows, web, native Magic Todo, and performance run when the tested pull request tree changes their inputs. Merge queues, weekly schedules, and manual runs exercise the platform jobs. Pushes to `develop` and `main` run the independent host checks after merge and run performance diagnostics when the push changes performance-sensitive inputs. Feature branch pushes use the pull request run for validation.

```mermaid
flowchart LR
  Event --> Scope
  Event --> Fast[Workflow, code quality, Flutter tests, local tooling, PowerShell, security]
  Scope --> Android[Android safe APK, launch and journeys]
  Scope --> Desktop[Windows and web builds and startup]
  Scope --> Native[Windows GGUF runtime]
  Scope --> Performance[Windows workload and speech benchmarks]
  Scope --> Release[Manual Android signing preflight]
  Scope --> Gate[Repository quality gate]
  Fast --> Gate
  Android --> Gate
  Desktop --> Gate
  Native --> Gate
  Performance --> Release
  Performance --> Gate
  Release --> Gate
```

| Job | Runner | Typical time estimate | Evidence |
|---|---|---:|---|
| Determine validation scope | Ubuntu 24.04 | 1 minute | Scope outputs |
| Workflow validation | Ubuntu 24.04 | 1 minute | actionlint, wrapper validation and local reference check |
| Flutter analysis and generated code | Ubuntu 24.04 | 3–7 minutes | Analyzer, formatter comparison and generated file diff |
| `host-tests` | Windows 2022 | 3–7 minutes | Flutter JSONL, LCOV, application and Magic Todo totals, and per-file instrumentation inventory |
| `local-tooling` | Ubuntu 24.04 | 2–5 minutes | `local-tooling-test-results` with JUnit XML |
| PowerShell and launch guards | Windows 2022 | 1–3 minutes | Script parse and guard outcomes |
| Security and Python lint | Ubuntu 24.04 | 2–6 minutes | Redacted Gitleaks, Bandit diagnostics, and Python, Dart, web tooling, Gradle and llama.cpp advisory reports |
| `android-acceptance` | Ubuntu 24.04 | 9–18 minutes | Safe APK metadata and checksum, install and launch logs, Flutter JSONL, failure logcat and screenshots |
| Web release and Chrome startup | Ubuntu 24.04 | Up to 20 minutes | Web package scope, first-frame and Today readiness samples, release IndexedDB workload, browser recovery checks and a failure screenshot |
| Windows release build and startup | Windows 2022 | 4–12 minutes | Release compilation and runner window check |
| Windows native Magic Todo runtime | Windows 2022 | 7–20 minutes | Checksummed GGUF import, rejection and five generation cases |
| Windows synthetic workload and native speech diagnostics | Windows 2022 | 3–9 minutes | Raw samples, median, p95 and maximum across four task volumes and offline decoding |
| Android release preflight | Windows 2022 | 10–25 minutes | Production-shaped APK metadata and checksum from a disposable certificate |
| Repository quality gate | Ubuntu 24.04 | Under 1 minute | Expected and actual result for every upstream job |

## Validation policy

- Require **Repository quality gate** from GitHub Actions in the `develop` and `main` rulesets after a successful PR run establishes the context. `host-tests` and `android-acceptance` keep their previous names. Remove individual platform job requirements when switching to the consolidated gate so a scoped skip is evaluated by that gate. Require an up-to-date merge ref or use a merge queue. Require review for `.github/**`, `tool/ci/**` and dependency lock changes. Scheduled and manual workflows become available after the workflow reaches the default branch.
- Flutter jobs resolve the committed pub lock using an exact SDK. Windows and Linux use the same Python hashes. Follow the [dependency security guide](dependency-security.md) to maintain the local tooling test lock. Python lint enforces parsing and definite undefined-name errors. The Dart formatter prints all drift and rejects unformatted files outside the measured baseline list. Remove a baseline entry when that file is formatted.
- The ordinary Flutter suite has one opt-in native speech test, which runs with the speech fixture in the performance job.
- Hive tests use temporary directories. For version rollback to a build with an older adapter, use the verified isolated snapshot restore in [storage upgrade and rollback](../operations/storage-upgrade-and-rollback.md).
- Android installs only `com.example.momentum.dev` on the job emulator after verifying package, launcher, debuggable flag, release version, checksums and required native libraries across three ABIs. The emulator can exercise recorder start, cancel, navigation and reopen. Operator speech scenarios in `voice_assistant_device_test.dart` still require a physical audio test session.
- The web smoke test uses locked Playwright Core to launch the runner's installed Chrome through DevTools pipes. The release runs in a fresh loopback-only context and records Flutter's first frame, Today readiness, and any browser errors. Requests to external origins fail the smoke test. With Chrome installed, run `npm ci --prefix tool/ci/web` and `node tool/ci/web/smoke.mjs` after `flutter build web --no-web-resources-cdn`.
- The Windows runtime test downloads the publisher's Apache-2.0 Qwen 1.5B fixture at an immutable revision and verifies the SHA-256 the app already accepts, including on cache hits. The smaller 0.5B fixture did not consistently produce valid results for the existing acceptance cases. CI compiles the C++ bridge with the x64 AVX2 option in Release mode against pinned llama.cpp v1.2.0, then loads that DLL from the Flutter integration test. Generations use an imported model in temporary application storage.
- The security job configures the bridge against the exact llama.cpp pin and queries OSV. CMake rejects the RPC backend and server targets and disables dynamic backend loading. For v1.2.0's exact commit only, the audit records CVE-2026-155920 and CVE-2026-158483 as excluded because both affect the RPC server. Every other advisory fails the job. The security artifact retains the configuration log and all returned advisory IDs. [CVE-2026-155920](https://www.cve.org/CVERecord?id=CVE-2026-155920), [CVE-2026-158483](https://www.cve.org/CVERecord?id=CVE-2026-158483)
- Windows diagnostics record 25 samples per storage metric at 100, 1,000, 5,000 and 10,000 tasks, plus 12 native speech decodes. Capture `flutter --version --machine` in `sdk.json` and run `python tool/ci/report_performance.py current.log --commit SHA --sdk sdk.json --baseline previous.json` to compare runs on a matching host, SDK, build mode and fixture. Both median and p95 must exceed the baseline by 50% and 500 μs for the comparison to fail. Shared CI runs validate sample completeness and correctness. Collect the paired release or profile measurements separately using the [Phase 08 reproduction commands](../performance/phase08/README.md#reproduction-and-budgets).
- Manual signing preflight requires the synthetic performance job to pass and builds the isolated `upgrade` flavor with a disposable keystore. It verifies the candidate and retains public metadata. The separately approved production workflow uses the distribution baseline and protected credentials described in the [Android release runbook](../operations/android-release.md).

## Flutter coverage gates

The required `host-tests` job collects line and branch coverage in the same Flutter test run. It uses two workers to reduce contention between Windows widget and storage tests. It enforces the application floors in `APP_LINE_COVERAGE_FLOOR` and `APP_BRANCH_COVERAGE_FLOOR` in `checks.yml`. Raise each floor as a passing full-suite run on the pinned CI SDK verifies higher coverage. The target floors are 85% line and 80% branch. Keep each floor at or below its verified unrounded percentage. Magic Todo uses its original covered fractions, 366/369 lines and 126/129 branches, as percentage floors over the existing six-file scope. They display as 99.19% and 97.67%.

The `flutter-test-results` artifact contains `ci-results/flutter.jsonl`, `coverage/lcov.info`, and `ci-results/coverage.json`. The JSON report includes gate floors, per-source hit and total counts, omitted Dart files, and instrumented sources with no branch records. A branchless file can legitimately emit no branch records. Files with no LCOV record have no measured executable-line or branch denominator. Inspect the instrumentation inventory alongside the totals when comparing runs. Android, native runtime, browser startup and local tooling jobs publish their own evidence.

See the test inventory, measured milestones and device results in the [QA coverage report](../archive/audits/flutter-and-sync-qa.md).

Run the host suite and compare it against the final application targets.

```sh
flutter test --no-pub --concurrency=2 --coverage --branch-coverage --machine
python tool/check_magic_todo_coverage.py coverage/lcov.info --minimum-app-line 85 --minimum-app-branch 80 --json coverage/coverage.json
```

## Local commands

Run `flutter pub get --enforce-lockfile`, `flutter analyze --no-pub`, `flutter test --no-pub --coverage --branch-coverage --machine` and `python tool/check_magic_todo_coverage.py coverage/lcov.info`. Use a clean checkout for the whole-tree analyzer and generator. Run `powershell -File tool/ci/test_powershell.ps1` for script syntax, cleanup and launch guards.

```bash
python -m pip install --require-hashes --only-binary=:all: -r tool/ci/requirements-test.txt
python -m pytest -q tools/data_recovery/test_recover.py tool/ci/test_coverage.py \
  tool/ci/test_production_release.py tool/ci/test_android_signing.py \
  tool/ci/test_android_backup_policy.py
```
