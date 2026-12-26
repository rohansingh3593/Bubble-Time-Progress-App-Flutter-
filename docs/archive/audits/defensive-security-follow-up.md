# Defensive security and reliability follow-up

## A. Executive summary

Reviewed branch `bugfix/final-audit-findings` at `a0a3daf7f0582bc17256bb278c42289828d0eec4`, which matched the fetched remote branch before changes. The merge base with `origin/develop` was `1f8242613f683cc51df104ae1e7d43243ba51607`. The implementation is in the working tree, so Git HEAD still identifies the baseline. The working-tree SHA-256 is `4a979770dce493f843f4beb15bca47681e18ea3abb3a59eecb19376a55ad8a81`, computed from the sorted relative names and exact file-content digests of the 17 changed implementation, test and runbook files, excluding this report.

Synthetic regressions reproduced protected task responses after a credential became invalid, oversized creates and merged updates reaching the database, and release evidence passing with an insufficient coverage result or without raw runner output. The corrections revalidate task authorization across the database and response boundaries, enforce the paginated protocol's size limit on each prospective write, provide a bounded owner-authorized recovery export, and verify hybrid qualification evidence against a versioned gate policy and authenticated raw artifacts.

### Methodology, scope and assumptions

Cloudflare's guidance informed the review scope, source tracing, independent verification and reporting of environment-dependent controls. The review used the repository's documentation as reference material and ran the project's own tests. [Cloudflare README](https://github.com/cloudflare/security-audit-skill/blob/main/README.md) [Skill methodology](https://github.com/cloudflare/security-audit-skill/blob/main/skills/security-audit/SKILL.md) [Threat modeling](https://github.com/cloudflare/security-audit-skill/blob/main/skills/security-audit/THREAT-MODEL.md) [Diff review](https://github.com/cloudflare/security-audit-skill/blob/main/skills/security-audit/DIFF-REVIEW.md) [Validation and reporting](https://github.com/cloudflare/security-audit-skill/blob/main/skills/security-audit/VALIDATION-AND-REPORTING.md)

| Trust boundary | Assumption and source review coverage | Verification limit |
|---|---|---|
| Credential to REST response or WebSocket delivery | A synthetic caller can hold a credential that expires or is revoked during a task operation. Review traced write admission, later reads, REST disclosure, subscriber checks and retry. | Controlled policy changes and disposable MongoDB establish local behavior. Hosted revocation configuration and enforcement require owner verification. |
| MongoDB record to Flutter's authoritative local state | A valid owner can submit an oversized change, and historical records can exceed the current page budget. Review traced UTF-8 encoding, revision checks, owner-isolated export, snapshot staging and the outbox. | Synthetic MongoDB and Flutter fixtures establish the tested paths. Supported historical identifiers and platform recovery limits are recorded below. |
| Qualification producer to Android release promotion | Evidence from an allowed producer still requires trusted assertions, raw output, candidate provenance and a distinct reviewer. Review traced intake and promotion against that policy. | Synthetic artifacts establish local enforcement. GitHub settings were queried read-only. A hosted run on the exact signed candidate remains pending. |

Runtime evidence used deterministic test doubles, disposable loopback MongoDB, disposable Android emulators, synthetic accounts and test signing material. Local toolchain builds ran in the managed Windows workspace. Cloudflare's prescribed separate target sandbox with a read-only source mount, controlled environment and egress, and explicit resource limits was outside this run's coverage. The test results are project regression evidence from a targeted remediation review. [Cloudflare container and target sandbox guidance](https://github.com/cloudflare/security-audit-skill/blob/main/containers/README.md)

## B. Resolution matrix

| ID | Original behavior | Correction or validation | Evidence | Status |
|---|---|---|---|---|
| AUTH-01 | Task creation could reread and return task data following an admitted write after the credential expired or was revoked. | Recheck before and after separate reads, immediately before writes, and before HTTP disclosure. Use the committed CAS post-image for authorized subscribers when the originating credential becomes invalid. | Deterministic lifecycle checks, independent source review, real MongoDB retry, Flutter outbox reconciliation. | Resolved in source. |
| DATA-01 | Creates and merged updates could store records that blocked every authoritative paginated snapshot for the owner. | Enforce one encoded-byte budget at each CAS attempt. Keep oversized historical records intact and allow authenticated bounded BSON export followed by a reviewed revision-checked correction. | Exact-boundary, Unicode, escaping, CAS, cross-account, recovery and Flutter interruption tests. | Resolved for supported record identifiers and revisions. Historical exceptions follow the documented recovery escalation. |
| REL-01 | A workflow could supply its own expectations and summary with insufficient execution evidence. | Pin policy and approved producer identity. Verify raw outputs at intake and promotion for hybrid gates. Preserve distinct review for every gate, with manual source evidence for manual gates. | Gate-policy fixtures and exact candidate, producer, run, digest and threshold checks. | Resolved in source. Hosted qualification remains pending. |
| VALIDATION-01A | Hosted GitHub policies needed owner confirmation. | Queried environment, branch, rules, variable and secret-name settings read-only. | Findings listed below. | Production blockers confirmed. |
| VALIDATION-01B | Hosted sync controls needed environment evidence. | Checked source and disposable infrastructure. | Singleton and readiness tests, binary owner/task behavior and local snapshot bounds. | Hosted topology and enforcement unverified. |
| VALIDATION-01C | A platform recovery might reintroduce an earlier disconnect state on the same device. | Tested reviewed portable recovery against a surviving native credential and checked Android backup allowlists. | Flutter host test, Android API 37 integration, XML policy tests and platform implementation review. | Portable recovery verified on the same emulator. Platform full restore with a surviving credential remains unconfirmed. |

### Hosted owner checks

| Control | Read-only result or remaining verification |
|---|---|
| Production reviewer, self-review and administrator bypass | `Production` exists and has a branch policy. Required reviewers are absent, self-review prevention is unconfigured, and administrator bypass is enabled. |
| Evidence reviewer and protected evidence archive | The `release-evidence-review` environment and `android-release-evidence` branch both returned HTTP 404. Effective archive branch rules returned no entries. The existing verification depends on the review environment and a protected manual archive. |
| Protected candidate and policy source | The hosted `main` branch reported `protected: false`. Classic protection was absent and the effective rules endpoint returned no entries. |
| Approved producer identities | `ANDROID_QUALIFICATION_PRODUCERS` was unavailable. Configure the exact approved workflows and manual actor IDs, and the independently approved performance comparator required by the policy. |
| Production signing scope | The four required signing secret names were absent from both readable scopes, repository and production environment. No values were requested. |
| Release asset restrictions | Immutable releases reported disabled. The authenticated collaborator listing showed one repository writer. Action and app-level release-asset permissions and historical enforcement remain unverified. |
| Ledger and tag protections | The release ledger returned no effective branch rules, and the tag rulesets query returned no entries. The production preflight requires active restrictions for both. |
| Hosted sync deployment | No authorized staging endpoint, database or host configuration was available. Confirm singleton execution with API-only writes, binary MongoDB collation for owner/task identifiers, HTTPS and trusted proxy configuration, ingress and egress limits, process resource and concurrency bounds, and read/write ACLs on the revocation file. |

GitHub environment and protection checks covered the repository configured as `origin`. The review left hosted settings unchanged. [GitHub deployment environments](https://docs.github.com/en/actions/concepts/workflows-and-actions/deployment-environments)

Android's standard full restore can clear application data for packages using its default backup agent. Momentum uses that agent. Running a package restore through that path would violate the data-preservation constraint and could remove the credential needed for the check. On a disposable API 37 emulator, the supported portable import preserved a synthetic Android Keystore credential after simulated failed cleanup, retained its original ciphertext, restored reviewed journal content, and issued zero new session requests when Hive and its service reopened. The test used an intercepted positive control to prove that a stored credential was eligible for automatic restoration beforehand. The Android allowlist separately covers current Hive data and attachments. Platform rollback with a surviving Android Keystore credential remains a distinct production qualification item. [Android backup testing](https://developer.android.com/identity/data/testingbackup) [Android platform restore implementation](https://raw.githubusercontent.com/aosp-mirror/platform_frameworks_base/main/services/backup/java/com/android/server/backup/restore/FullRestoreEngine.java)

## C. Changed files

| File | Change | Reason | ID |
|---|---|---|---|
| `backend/main.py` | Added authorized read boundaries, exact write projections and CAS checks, and the recovery route. | Protect task disclosure, write integrity and recovery access. | AUTH-01, DATA-01 |
| `backend/security.py` | Reused the generic invalid-credential response. | Keep authorization failures consistent and free of task content. | AUTH-01 |
| `backend/task_snapshot.py` | Centrally bounded task records and exposed recoverable references and BSON export. | Preserve snapshot integrity and existing oversized content. | DATA-01 |
| `backend/sync_test_support.py` | Adapted storage fixtures to exact record identity CAS and observed reads. | Exercise the storage contract in deterministic tests. | AUTH-01, DATA-01 |
| `backend/test_security.py` | Added credential lifecycle checks before and after admitted writes and reads. | Detect authorization and disclosure regressions. | AUTH-01 |
| `backend/test_sync.py` | Added merged-size, encoding, concurrent update, MongoDB recovery and retry checks. | Verify the exact committed contents and full snapshot recovery. | AUTH-01, DATA-01 |
| `lib/services/api_client.dart`, `lib/services/hive_service.dart` | Added size-specific API handling and recoverable sync feedback. | Preserve local edits while an upload requires correction. | DATA-01 |
| `test/cloud_sync_test.dart` | Added credential retry, oversized snapshot/write and portable recovery checks. | Verify retained pending data, complete snapshot application and disconnect behavior. | AUTH-01, DATA-01, VALIDATION-01 |
| `integration_test/android_secure_credential_test.dart` | Added reviewed portable recovery with Android Keystore storage and a simulated failed credential clear. | Verify original ciphertext survives and Hive reopen leaves sync disconnected. | VALIDATION-01 |
| `tool/ci/qualification_policy.py`, `tool/ci/release_evidence.py` | Added trusted policy, raw evidence verification and receipt provenance. | Enforce approved requirements and reverify them before promotion. | REL-01 |
| `tool/ci/check_test_results.py` | Shared the existing line and branch coverage floors with the release qualification policy. | Keep both gates on the same approved thresholds. | REL-01 |
| `tool/ci/test_release_evidence.py` | Added source authenticity, raw execution and trusted threshold checks. | Exercise the authorization and evidence contracts with synthetic artifacts. | REL-01 |
| `.github/workflows/release-evidence.yml` | Updated evidence inputs and workflow guidance. | Route reviewed manual evidence and hybrid runner output through intake. | REL-01 |
| `docs/BACKEND_DEPLOYMENT.md`, `docs/PRODUCTION_RELEASE_CHECKLIST.md` | Documented safe record recovery, sync authorization and evidence collection. | Explain verified workflows and deployment requirements. | AUTH-01, DATA-01, REL-01 |
| `docs/DEFENSIVE_SECURITY_FOLLOWUP.md` | Recorded scope, evidence and remaining release checks. | Make the review reproducible. | All |

## D. Independent regression results

An entry marked Existing names a retained regression case. An entry marked Unmeasured identifies a scenario that was verified after the fix without a separate baseline run. Only failed tests recorded on the untouched baseline are cited as reproductions.

| Test | Scenario and expected result | Before fix | After fix |
|---|---|---|---|
| AUTH-T01 | Valid creation returns its normal successful response. | Existing | Pass |
| AUTH-T02 | Expiry before submission blocks the write. | Pass | Pass |
| AUTH-T03 | Revocation before submission blocks the write. | Existing | Pass |
| AUTH-T04 | Expiry during the admitted write withholds the protected response. | Fail | Pass |
| AUTH-T05 | Revocation during the admitted write withholds the protected response. | Fail | Pass |
| AUTH-T06 | Expiry immediately after the write prevents its follow-up read. | Fail | Pass |
| AUTH-T07 | Revocation immediately after the read withholds the protected response. | Fail | Pass |
| AUTH-T08 | Invalid originating credential receives no concurrent edit content. | Fail | Pass |
| AUTH-T09 | Valid originating credential retains the documented latest-read behavior. | Existing | Pass |
| AUTH-T10 | An admitted write that commits survives later revocation. | Unmeasured | Pass |
| AUTH-T11 | A current authorized subscriber receives the committed notification. | Unmeasured | Pass |
| AUTH-T12 | Existing subscription closes according to its expiry or revocation deadline. | Existing | Pass |
| AUTH-T13 | Reauthorization and retry reconcile the committed identity once. | Unmeasured | Pass |
| AUTH-T14 | Another account cannot read the task. | Existing | Pass |
| AUTH-T15 | Unavailable revocation source fails closed. | Fail | Pass |
| AUTH-T16 | Authentication errors carry no protected task content. | Fail | Pass |
| AUTH-T17 | Creation, updates, deletes, REST and WebSocket sync pass. | Existing | Pass |
| DATA-T01 | Ordinary tasks remain acceptable. | Existing | Pass |
| DATA-T02 | The exact supported byte boundary is writable and synchronizable. | Unmeasured | Pass |
| DATA-T03 | One byte over the boundary is rejected before commit. | Fail | Pass |
| DATA-T04 | Multibyte Unicode is evaluated as UTF-8. | Unmeasured | Pass |
| DATA-T05 | JSON escape expansion counts against the byte budget. | Unmeasured | Pass |
| DATA-T06 | Oversized merged patch is rejected and preserves the original. | Fail | Pass |
| DATA-T07 | A competing revision forces size re-evaluation of the actual winner. | Unmeasured | Pass |
| DATA-T08 | The historical oversized record blocks completion with a bounded recovery path. | Unmeasured | Pass |
| DATA-T09 | A later-page 413 leaves local authoritative storage intact. | Existing pagination guard | Pass |
| DATA-T10 | Oversized upload keeps local edits and the outbox entry. | Unmeasured | Pass |
| DATA-T11 | The authorized owner exports the original document losslessly. | Unmeasured | Pass |
| DATA-T12 | Other owners receive no recovery record. | Unmeasured | Pass |
| DATA-T13 | An explicit revision-checked correction restores the full snapshot. | Unmeasured | Pass |
| DATA-T14 | A page with an exact-limit record and continuation stays within its cap. | Unmeasured | Pass |
| DATA-T15 | Legacy snapshot returns a controlled size error without a partial list. | Existing legacy contract | Pass |
| DATA-T16 | A 100,000-row dataset preserves content and uses bounded pages. | Unmeasured | Pass on MongoDB and Flutter |
| DATA-T17 | Nested fields and values remain intact when supported. | Existing | Pass |
| REL-T01 | Trusted policy and complete authenticated runner output pass. | Unmeasured | Pass |
| REL-T02 | Producer-selected lower coverage target has no effect. | Fail | Pass |
| REL-T03 | Arbitrary passing assertion cannot qualify a hybrid gate. | Unmeasured | Pass |
| REL-T04 | Missing required scenario fails. | Unmeasured | Pass |
| REL-T05 | Runner test failure fails qualification. | Unmeasured | Pass |
| REL-T06 | Skipped mandatory runner case fails qualification. | Unmeasured | Pass |
| REL-T07 | Successful workflow without required runner output fails. | Fail | Pass |
| REL-T08 | Claimed summary must match computed metrics. | Unmeasured | Pass |
| REL-T09 | Measurements exceeding a trusted budget fail. | Unmeasured | Pass |
| REL-T10 | Candidate or commit mismatches fail. | Existing | Pass |
| REL-T11 | Mismatched raw report checksum fails. | Unmeasured | Pass |
| REL-T12 | Unauthorized evidence producer fails. | Existing | Pass |
| REL-T13 | Different effective policy or comparator fails. | Unmeasured | Pass |
| REL-T14 | Authorized reviewed manual evidence qualifies a manual gate. | Existing | Pass |
| REL-T15 | Manual evidence cannot be labeled or substituted for hybrid evidence. | Unmeasured | Pass |
| REL-T16 | All required candidate receipts pass the evidence gate before existing approval. | Unmeasured | Pass locally |

### Baseline fixtures

- AUTH-01 ran `python -m pytest -q backend/test_security.py -k auth_01 --tb=short -p no:cacheprovider` before source edits. The run produced 9 failures, 1 pass and 49 deselections. The failures exercised post-write and post-read invalidation paths.
- Final AUTH review added two fault fixtures for a failed canonical read after MongoDB acknowledged a write. Before the follow-up correction, a valid subscriber missed the event and an invalid originating session received an infrastructure response instead of 401. Both cases now pass. A separate pre-fix WebSocket fixture exposed a serialization failure on an existing BSON date. REST, snapshot and subscriber output now agree while MongoDB retains the date type.
- DATA-01 ran `python -m pytest -q backend/test_sync.py -k data_01 -p no:cacheprovider` with the initial two regression fixtures. Both returned the original HTTP 200 instead of the expected 413. There were 37 deselections.
- REL-01 ran `python -m pytest -q tool/ci/test_release_evidence.py -k rel01 -p no:cacheprovider`. Both source-evidence regressions failed, with 16 other cases deselected.

## E. Complete test execution

Counts are rows in the named run and overlap for focused suites. The Flutter host lane allows one exact native-only fixture, which passed separately with native execution enabled.

| Suite | Executed | Passed | Failed | Skipped | Evidence |
|---|---:|---:|---:|---:|---|
| Backend REST, authorization, revocation, WebSocket, sync, error handling and readiness with actual standalone and replica-set MongoDB | 135 | 135 | 0 | 0 | 14 additional subtests. Lines 1,096/1,136 (96.48%) and branches 329/356 (92.42%). `backend.xml`, `backend-coverage.json` |
| Independent targeted backend run after final AUTH changes | 134 | 134 | 0 | 0 | 14 additional subtests. `.dart_tool/auth-01-mongo.xml` |
| Flutter unit and widget suite, including Hive, backward compatibility, disconnect, pagination and offline sync | 456 | 455 | 0 | 1 | `flutter.jsonl`. App coverage 88.00% line and 74.95% branch, above 87% and 74%. Magic Todo coverage 99.20% line and 97.69% branch. |
| Flutter native offline voice | 1 | 1 | 0 | 0 | Opt-in fixture matching the host skip. |
| Flutter live REST and WebSocket sync through FastAPI and disposable MongoDB | 1 | 1 | 0 | 0 | `live-sync-retry/result.json` retains the persisted MongoDB record check. |
| Large synthetic owner snapshot and warm Flutter pull | 2 | 2 | 0 | 0 | `backend-100k.json`, `client-100k/summary.json` |
| Android Keystore lifecycle and portable recovery on API 37 | 2 | 2 | 0 | 0 | Dedicated `safeDebug` app, actual Keystore, blocked atomic write and cleanup, and reviewed import with a retained credential. `android-credential-recovery.log` |
| Release evidence, production checks and coverage policy | 77 | 77 | 0 | 0 | 96 additional subtests. Approved exact candidate and raw-evidence checks passed locally. |
| Complete local CI and performance tooling | 121 | 121 | 0 | 0 | 129 additional subtests, including F01–F02 release and signing controls. `tooling.xml` |
| Data recovery tools and disposable MongoDB restore drill | 4 | 4 | 0 | 0 | Three recovery tests and one isolated filesystem restore. Record and index hashes, identity uniqueness and account snapshots verified. `data-recovery.xml`, `mongo-recovery.json` |
| Local unsigned Android release build | 1 | 1 | 0 | 0 | Verified package, fixture version, embedded source metadata, voice assets, all three ABIs and unsigned structure. `unsigned-apk.json` |
| Android Build Tools disposable signing | 1 | 1 | 0 | 0 | Package identity, alignment, signature, fingerprint verification and fixture-key cleanup. |
| PowerShell guard and recovery suites | 3 | 3 | 0 | 0 | Android QA guard, guarded repository cleanup and launch reliability. |

Evidence files with names listed on their own are under `.dart_tool/followup-validation/`. The live sync fixture initially hit a Windows Flutter compiler-cache collision while two test jobs ran in the same checkout. Its serialized retry passed. Flutter analyzed `lib test integration_test tool` with no issues, and focused Dart analysis passed after adding the Android case. Ruff, Bandit, the workflow path checker and Actionlint passed. The Graphify AST update completed with 7,436 nodes and 11,714 edges. It repaired existing graph metadata as part of the local refresh.

The local unsigned APK was built from the working tree using the baseline SHA as fixture metadata, synthetic version `0.0.104+104`, and Flutter 3.50.2. CI remains pinned to Flutter 3.50.3. The first build attempts exposed missing synthetic reservation metadata and a debug plugin registrant left by the device test. The release build passed after supplying the metadata and running normal dependency and plugin generation. The repository's unsigned verifier then verified the package, metadata and unsigned structure. Its SHA-256 is `0943f52cd5cfd8f207faf12c3ea0ac240548ecc42821b62ef8dd2cd4b31efc87`.

The retained local Phase 01–11 suite includes persistence, storage upgrades, authorization, feature and UI workflows, error handling, performance and release tooling, coverage gates and operational readiness. The F01 evidence and F02 signing suites passed alongside the F03 credential/disconnect and F04 pagination/snapshot regressions. Physical Android device performance, historical production-signed upgrades, hosted staging and on-call controls remain production qualification items.

The backend benchmark verified 100,000 matching tasks alongside 100,000 belonging to a separate owner. The 500-page pull peaked at 89,611 response bytes against a 524,288-byte cap. Python traced allocations peaked at 1,017,865 bytes during the pull. The legacy route returned HTTP 413 with no task list, and both owners' record counts remained intact. Flutter verified 100,000 local rows and the benchmark's sparse remote edits. The warm pull took 106.8 seconds, with about 298.4 MB observed process RSS. Flutter's staging budget and identity indexes still apply, and physical Android limits need qualified measurements.

### Reproduce locally

Start disposable loopback MongoDB standalone and replica-set fixtures using `tool.performance.backend_snapshot.disposable_mongo` with the locked test dependencies. Set `MOMENTUM_TEST_MONGO=1`, `MOMENTUM_TEST_MONGO_PORT` and `MOMENTUM_TEST_MONGO_REPLICA_PORT` to their fixture values. Run Flutter test processes sequentially in one checkout. The [F01–F04 verification report](final-audit-remediation.md) includes exact coverage-gate and device toolchain commands.

Windows PowerShell

```powershell
$py = './.venv_backend/Scripts/python.exe'
$dart = 'C:/development/flutter/bin/cache/dart-sdk/bin/dart.exe'
$flutterTool = 'C:/development/flutter/bin/cache/flutter_tools.snapshot'
$mongo = 'C:/Program Files/MongoDB/Server/9.0/bin/mongod.exe'
$env:Path = 'C:/Program Files/Git/bin;' + $env:Path
& $py -m coverage run --rcfile=backend/.coveragerc -m pytest -q backend
& $py -m pytest -q tool/ci tool/performance tools/data_recovery -p no:cacheprovider
& $dart $flutterTool test --no-pub --concurrency=2 --coverage --branch-coverage
& $py tool/ci/live_sync.py --flutter-sdk 'C:/development/flutter' --mongod $mongo --results-dir .dart_tool/followup-validation/live-sync-retry
& $py -m tool.performance.client_snapshot --flutter-sdk 'C:/development/flutter' --mongod $mongo --counts 100000 --warm-local --results-dir .dart_tool/followup-validation/client-100k
```

Linux

```bash
python -m coverage run --rcfile=backend/.coveragerc -m pytest -q backend
python -m pytest -q tool/ci tool/performance tools/data_recovery -p no:cacheprovider
flutter test --no-pub --concurrency=2 --coverage --branch-coverage
python tool/ci/live_sync.py --mongod "$(command -v mongod)" --results-dir .dart_tool/followup-validation/live-sync-retry
python -m tool.performance.client_snapshot --flutter-sdk "$FLUTTER_SDK" --mongod "$(command -v mongod)" --counts 100000 --warm-local --results-dir .dart_tool/followup-validation/client-100k
```

On either platform the Android credential command is `flutter test --no-pub -d <disposable-emulator> --flavor safe --dart-define=MOMENTUM_TEST_ANDROID_CREDENTIALS=true integration_test/android_secure_credential_test.dart`. The opt-in voice check uses `flutter test --no-pub --dart-define=RUN_NATIVE_VOICE_TEST=true test/offline_voice_native_test.dart`.

## F. Data integrity and compatibility

- A successful MongoDB write remains committed when the originating credential becomes invalid. Subscriber delivery checks each subscriber's authorization. Client recovery fetches the same exact record and reconciles its pending operation without creating a duplicate.
- Rejection occurs before committing a new oversized create or merged update. A historical oversized task remains in MongoDB. A supported owner can export one lossless BSON document, validate and retain the original, and explicitly correct it using the original record ID and revision. A stale correction returns 409. Unsupported historical IDs or revision types require administrator-assisted read-only export and reviewed migration. The app keeps the affected snapshot non-authoritative until correction.
- Flutter preserves pending edits when the backend returns 413. A later-page failure discards staging and leaves the existing local database authoritative. Recovery followed by a complete snapshot can then reconcile changes.
- Legacy complete-snapshot routes keep their existing bounded success and error contract. REST task writes keep their identity, duplicate and merge behavior. Write field names must be literal top-level names so MongoDB persists the validated merged document. Supported nested JSON fields remain intact. Existing Hive schemas, Android backup allowlists and application IDs remain supported. The size change applies to newly created or corrected task images. Old records change only through an authorized correction.

## G. Updated affected ratings

| Area | Previous | Updated | Evidence and limitation |
|---|---:|---:|---|
| Security | 8.0 | 8.5 | Revocation rechecks, owner-isolated recovery and hybrid evidence provenance passed local tests. Hosted protections remain pending. |
| Functional correctness | 8.0 | 8.5 | Approved task response, concurrency, retry and snapshot completion behavior passed. |
| Error handling | 8.0 | 8.5 | Generic authorization failure, recoverable size error and offline queue preservation passed. |
| Data integrity | 8.5 | 9.0 | Committed-write retries, bounded paging and lossless recovery passed. Historical types outside the documented interface need review. |
| Backward compatibility | 7.0 | 7.0 | Legacy REST and local storage regressions passed. Historical Android and native platform rollback still need device qualification. Existing evidence receipts must use the revised policy. |
| Test coverage | 8.5 | 8.5 | New focused cases add boundary coverage while hosted and candidate-device evidence remain outstanding. |
| Production readiness | 6.5 | 6.5 | Confirmed hosted configuration gaps prevent production promotion. |

## H. Final merge verdict

**CONDITIONAL APPROVAL.** Local evidence supports pre-merge review of the remediation. The independent source review traced authorization and data preservation through write, response, retry and recovery, and traced policy provenance through intake and re-verification before release promotion. No new high or critical finding was identified within the reviewed scope.

**Merge conditions.** Review the final diff, including the trusted policy changes, and run the protected repository quality gate for the exact committed candidate. Hosted protected-main status checks are currently unconfigured. The changes remain on `bugfix/final-audit-findings` for independent review.

**Production release blockers.** Configure and verify hosted main, release ledger and tag protection, evidence and production independent reviewers with self-review and administrator bypass disabled, a protected evidence archive, and scoped production signing and release-asset permissions. Register the approved candidate-specific staging and physical performance workflows and independently approved comparator, then collect current schema 3 receipts for the exact signed APK. Qualify the hosted sync configuration, operational recovery and physical device and historical upgrade checks. The supported platform restore case that preserves a previous credential and rolls back the disconnect marker remains unconfirmed. See the hosted checks in Section B.
