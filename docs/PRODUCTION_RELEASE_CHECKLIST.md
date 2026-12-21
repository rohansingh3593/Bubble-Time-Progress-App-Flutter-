# Production release checklist

Use this checklist with the [Android release runbook](ANDROID_RELEASE.md) and the [current release limitations](KNOWN_RELEASE_LIMITATIONS.md). Every gate needs evidence for the exact candidate. The owner authorizes publication and any separate backend production deployment.

## Before staging an APK

- [ ] Record the reviewed `main` commit. Verify effective repository rules and the protected environment settings with GitHub's API or Settings. Confirm the repository-controlled ledger exists and its writer, branch and release tags are protected. Resolve any duplicate legacy signing workflow before enabling release credentials.
- [ ] Inventory all supported genuine distributed APKs. Record each package, version name, code, certificate, checksum and distribution provenance. Compare the original production signing key to the trusted APK certificate through the approved `verify_only` run. Keep key material with its authorized custodians.
- [ ] Check the exact commit's repository quality gate and the synthetic Android A → B → C and A → C matrix. Check results for failed, cancelled or unexpected skipped work. Review coverage, dependency audits, the backend runtime CycloneDX SBOM and the redacted secret scan. Review and obtain owner approval for any allowed residual risk.
- [ ] Run `./pro.ps1 -Commit <sha> -Bump patch -StageOnly` in PowerShell or dispatch the same inputs in GitHub Actions. The workflow reserves an increasing code, verifies the signed release APK and stages a draft. Archive `release.json`, `build-provenance.json`, `SHA256SUMS.txt` and the original successful workflow run URL. Use the draft bytes throughout QA.

## Qualify the staged bytes

- [ ] Complete the [genuine historical upgrade matrix](STORAGE_UPGRADE_AND_ROLLBACK.md) with synthetic seed data in disposable environments. Verify canonical fields, stable IDs, attachments, relationships, auth behavior, pending writes, deletion markers and sync. Preserve archived source reports behind approved access and record their SHA-256 digests.
- [ ] Validate [staging deployment](BACKEND_DEPLOYMENT.md) against legacy clients and the candidate. Where the signed APK embeds the production hostname, use an owner-approved isolated QA network with split-horizon DNS for that hostname, valid TLS for that hostname, and production egress blocked. Confirm staging deployment identity before signing in with synthetic test accounts. Keep the verified APK digest and TLS checks in force. Check HTTPS, WSS, allowed origins, readiness, isolated data ownership, migration, and offline reconnection. Record the backend commit or deployment digest and relevant configuration identity. The current sync gates require a cloud-enabled candidate.
- [ ] Complete [device QA](PHYSICAL_DEVICE_QA.md) on physical Android hardware, the minimum and a recent API, and a constrained-memory target. Verify native AI and voice in release mode where supported. Check the source-linked Windows and Web release-mode job evidence and repeat business-critical behavior when affected.
- [ ] Record paired measurements on comparable targets and assess median, p95 and result correctness against the [performance acceptance criteria](PHASE_08_PERFORMANCE.md). Host benchmark execution alone leaves device performance pending.
- [ ] Exercise [monitoring and alert delivery](MONITORING_AND_ALERTING.md) and [disaster recovery](DISASTER_RECOVERY.md) in a disposable deployment. Prove an isolated backup restore and record measured RPO and RTO. Rehearse backend rollback and a compatible higher-code Android recovery APK.

## Archive and approve

Before the first qualification, configure `release-evidence-review` as a GitHub environment restricted to protected `main`. Require independent reviewers, turn on prevention of self-review and disable administrator bypass. If manual verification is used, create the `android-release-evidence` branch with reviewed writes and no force pushes. Store only sanitized synthetic test records there. Keep any sensitive extended logs in the approved private evidence store.

Set the administrator-controlled repository variable `ANDROID_QUALIFICATION_PRODUCERS` to an object with `manual` and `automated` maps. `manual` maps each approved producer role below to an array of authorized GitHub numeric user IDs. Find an account's ID with `gh api users/LOGIN --jq .id`. `automated` maps a gate to an array of approved workflow paths under `.github/workflows/`. Approve only workflows whose protected code runs the listed cases against the signed staged artifact. The repository quality and disposable-signing upgrade workflows provide separate regression checks. A gate whose producer mappings are empty cannot accept evidence until an authorized producer is configured.

| Gate | Manual producer role | Required check IDs |
|---|---|---|
| `historical-upgrades` | `historical-android` | Historical receipt and every required genuine path |
| `staging` | `staging` | `tls-and-readiness`, `existing-client`, `offline-reconnect`, `staging-migration` |
| `physical-device` | `device` | `release-device-journey`, `offline-sync`, `native-runtime`, `permissions` |
| `minimum-api`, `recent-api` | `device` | `release-installation`, `release-journey` |
| `constrained-memory` | `device` | `release-journey`, `restart-and-data-integrity` |
| `performance` | `performance` | `paired-median-and-p95`, `budget`, `result-correctness` |
| `recovery` | `operations` | `backup-restore`, `data-integrity`, `measured-rpo-rto` |
| `monitoring-alerts` | `operations` | `controlled-failure`, `delivered-alert`, `privacy-review` |
| `rollback` | `operations` | `backend-recovery`, `android-forward-release`, `data-integrity` |

Write the source report as UTF-8 JSON (512 KiB maximum) with `schema: 2`, `gate`, the exact `candidate` object from the draft's `release.json`, `runner` identifying the test environment, timezone-aware ISO 8601 `started_at` and `finished_at`, and `cases` keyed by all required check IDs. Each case holds `result` from the test execution, `observations` with its sanitized test steps, fixture and observed outputs, and a nonempty `assertions` array. Each assertion has `name`, `operator` (`eq`, `lte` or `gte`), `actual`, and `expected`. An equality assertion supports matching strings or Booleans and numerical comparisons require finite numbers. The verifier requires every case result to be `passed` and calculates every assertion from its recorded values. Historical reports additionally include `historical_receipt` as specified in the [runbook](ANDROID_RELEASE.md#historical-evidence-format) and use its scenario names as case IDs.

While the candidate is the `main` tip, submit the report through **Android release qualification evidence**. The following commands work in PowerShell and Bash with the placeholder values replaced.

```shell
gh workflow run release-evidence.yml --ref main -f gate=staging -f report_archive_commit=ARCHIVE_SHA
gh workflow run release-evidence.yml --ref main -f gate=staging -f source_artifact_id=ARTIFACT_ID -f source_artifact_sha256=ZIP_SHA256
```

For manual evidence, the role holder submits a full reviewed archive commit containing `qualification/CANDIDATE_COMMIT/GATE.json`. For automated evidence, the authorized workflow uploads exactly `source-report.json` as `release-source-GATE-APK_SHA256` in a successful first `workflow_dispatch` attempt on that protected `main` commit. The automated report's timestamps must fall within that execution. The approving reviewer compares the source file with underlying runner records and the draft identity, computes its SHA-256, and enters `approve sha256:SOURCE_REPORT_SHA256` in the environment approval comment. Calculate the file digest with `(Get-FileHash -Algorithm SHA256 -LiteralPath source-report.json).Hash.ToLowerInvariant()` in PowerShell or `sha256sum source-report.json` on Linux. The reviewer must be a different account from both the submitter and the automated run actor.

Record the intake run URL, Actions artifact ID and the ZIP SHA-256. Intake archives the complete source report bytes alongside their receipt. Promotion downloads both files and refetches the original report, verifies checksums and case results, and checks the intake origin, producer policy and independent approval. Reports are valid for 30 days from test start and require available GitHub artifacts and source records throughout promotion. Archive original reports and approval records independently of Actions retention.

Set `ANDROID_RELEASE_QUALIFICATION` to a JSON object with `schema` equal to `1`, the exact `candidate` from `release.json`, `build_run_id` and `build_run_attempt` from `build-provenance.json`, and `historical_sha256` from the final component of the historical-upgrades artifact name. Its `gates` object has one key for every gate above, including separate entries for `minimum-api` and `recent-api`. Each value has `status` equal to `"pass"`, the integer `artifact_id`, and `artifact_sha256` from GitHub's artifact metadata without the `sha256:` prefix. Use `gh api repos/OWNER/REPO/actions/runs/RUN_ID/artifacts --jq '.artifacts[] | {name,id,digest,expired}'` to retrieve these public receipt fields.

- [ ] An independent reviewer compares all archived reports with the exact APK and underlying records. Configure both protected evidence variables according to the [Android release runbook](ANDROID_RELEASE.md). Review GitHub's actual repository and environment settings again.
- [ ] The owner authorizes promotion for the exact version, commit, signer and APK digest. Dispatch promotion only after evidence review. The protected workflow promotes the existing draft bytes.
- [ ] After publication, independently verify the downloaded APK digest, signer and package and the tag-to-commit association. Check rollout, health, basic sync, error rates and delivery of release alerts. Record the approval, publication, and post-release checks in the release record.
