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

While the candidate commit is the `main` tip, use **Android release qualification evidence** for each passing gate. The intake job validates the report structure and binds its artifact to the exact candidate commit. The production reviewer verifies the underlying test records. Keep report details and private archive locations out of workflow inputs, which can be visible to repository users.

Each input is a JSON file with `schema` equal to `1`, `gate`, `candidate` copied from `release.json`, and `report`. For `historical-upgrades`, supply the complete sanitized historical receipt as `report`. For each other gate, supply `report.checks` with the check IDs in the table and boolean `true` values, and `report.source_reports_sha256` with hashes of the archived reports. Each source report records platform or service identity, fixture, steps, results, timestamps, and who verified it. Record the intake run URL and the Actions artifact ID and SHA-256 digest for each gate.

| Gate | Required check IDs |
|---|---|
| `historical-upgrades` | Historical receipt and required genuine paths |
| `staging` | `tls-and-readiness`, `existing-client`, `offline-reconnect`, `staging-migration` |
| `physical-device` | `release-device-journey`, `offline-sync`, `native-runtime`, `permissions` |
| `minimum-api`, `recent-api` | `release-installation`, `release-journey` |
| `constrained-memory` | `release-journey`, `restart-and-data-integrity` |
| `performance` | `paired-median-and-p95`, `budget`, `result-correctness` |
| `recovery` | `backup-restore`, `data-integrity`, `measured-rpo-rto` |
| `monitoring-alerts` | `controlled-failure`, `delivered-alert`, `privacy-review` |
| `rollback` | `backend-recovery`, `android-forward-release`, `data-integrity` |

Use GitHub CLI's JSON workflow input on PowerShell by assigning `$payload = @{ evidence = (Get-Content -Raw evidence.json) } | ConvertTo-Json -Compress` and then running `$payload | gh workflow run release-evidence.yml --ref main --json`. On Linux run `jq -n --rawfile evidence evidence.json '{evidence: $evidence}' | gh workflow run release-evidence.yml --ref main --json`. Archive the original reports independently of Actions retention. A missing or expired GitHub artifact blocks promotion.

Set `ANDROID_RELEASE_QUALIFICATION` to a JSON object with `schema` equal to `1`, the exact `candidate` from `release.json`, `build_run_id` and `build_run_attempt` from `build-provenance.json`, and `historical_sha256` from the final component of the historical-upgrades artifact name. Its `gates` object has one key for every gate above, including separate entries for `minimum-api` and `recent-api`. Each value has `status` equal to `"pass"`, the integer `artifact_id`, and `artifact_sha256` from GitHub's artifact metadata without the `sha256:` prefix. Use `gh api repos/OWNER/REPO/actions/runs/RUN_ID/artifacts --jq '.artifacts[] | {name,id,digest,expired}'` to retrieve these public receipt fields.

- [ ] An independent reviewer compares all archived reports with the exact APK and underlying records. Configure both protected evidence variables according to the [Android release runbook](ANDROID_RELEASE.md). Review GitHub's actual repository and environment settings again.
- [ ] The owner authorizes promotion for the exact version, commit, signer and APK digest. Dispatch promotion only after evidence review. The protected workflow promotes the existing draft bytes.
- [ ] After publication, independently verify the downloaded APK digest, signer and package and the tag-to-commit association. Check rollout, health, basic sync, error rates and delivery of release alerts. Record the approval, publication, and post-release checks in the release record.
