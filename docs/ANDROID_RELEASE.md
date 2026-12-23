# Production Android releases

GitHub Actions allocates the release version, tests the selected commit, and signs `com.example.momentum`. The protected workflow stages the signed APK for historical testing and promotes those same bytes after review. The in-repository `pubspec.yaml` version is used for development builds. Debug, profile, recovery, and upgrade QA builds have their own application IDs and signing inputs.

## Establish the distribution baseline

1. Obtain a verified copy of an APK already distributed through the production channel. Keep that APK and its SHA-256 with the release inventory. Account for every supported distribution channel and record the highest version code ever distributed and its version name.
2. Run `aapt dump badging shipped.apk` and `apksigner verify --print-certs shipped.apk`. Confirm the application ID is `com.example.momentum`. Record the public SHA-256 certificate fingerprint without colons. Verify the original signing key's public certificate against the shipped APK. For Play App Signing, verify the certificate on the APK installed by Play. The upload key serves a different purpose.
3. Stop the release setup if there is no trusted APK or distribution record, the package or certificate differs, or the installed app's signing key is unavailable to this distribution process. A new key cannot update existing installations unless the distribution channel and existing APK lineage support a verified key rotation. Investigate any older packages with another application ID as separate upgrade lineages.
4. For each approved APK, compare the bytes to the independently recorded distribution checksum. Save the public identity report alongside the historical inventory. Use the actual distribution signer when filling in the arguments.

   ```text
   python tool/ci/verify_apk.py shipped.apk <aapt> --historical --apksigner <apksigner> --build-name <version> --build-number <code> --signer-sha256 <fingerprint> --apk-sha256 <trusted-checksum>
   ```

## Configure GitHub once

Before making the credentials available, enable an active ruleset for `main` with a required pull request, at least one approval, dismissal of stale approvals, the required `Repository quality gate` check, and no bypass, force pushes, or deletions. Require the same CI check for merging into `develop`. In the `production` environment, set **Selected branches and tags** with exactly one branch rule for `main`, add required reviewers, prevent self-review, and disable administrative bypass. Review workflow and release-tool changes in the pull request. The preflight job checks effective release-branch, ledger, tag and environment protections before the approval job can receive secrets. [GitHub deployment protections](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments)

Create `android-release-ledger` from a reviewed commit. Restrict ledger updates to the release GitHub App. Use a separate ruleset without bypass to block deletion and force pushes. Apply the corresponding creation and immutability rules to `android-v*` release tags.

Audit the branch and tag ruleset bypass actor lists as repository owner. The read-only release preflight can verify active rules and the environment settings. GitHub only returns bypass actors to principals with ruleset write access. Record which rules allow the release App to create tags and update the ledger and which independent rules prohibit edits to published tags and branch history. [GitHub ruleset API](https://docs.github.com/en/rest/repos/rules)

Install a dedicated GitHub App on this repository with **Contents: Read and write**. Store its ID as the `ANDROID_RELEASE_APP_ID` environment variable and its private key as the `ANDROID_RELEASE_APP_PRIVATE_KEY` environment secret. The workflow's default `GITHUB_TOKEN` is read-only. The App writes version reservations and release receipts to `production/android-ledger.json` on the ledger branch. Keep this branch and its history when changing workflow filenames or CI runners.

Configure the following in the protected `production` environment.

| Variables | Values |
|---|---|
| `ANDROID_PRODUCTION_CERT_SHA256` | Verified 64-hex public certificate fingerprint |
| `ANDROID_BASELINE_APPLICATION_ID` | Application ID read from the verified distributed APK. The current release workflow requires `com.example.momentum`. |
| `ANDROID_BASELINE_VERSION_NAME`, `ANDROID_BASELINE_VERSION_CODE` | Verified version name and highest previously distributed code |
| `ANDROID_BASELINE_APK_SHA256` | SHA-256 checksum from the independently verified distributed APK. Stage, promote, and signing verification require it. |
| `ANDROID_HISTORICAL_UPGRADE_EVIDENCE` | Sanitized, independently reviewed JSON receipt for the exact staged candidate. Required at promotion. |
| `ANDROID_RELEASE_QUALIFICATION` | Reviewed promotion JSON identifying the signed candidate, original build run and all required qualification artifacts. Required at promotion. |
| `ANDROID_RELEASE_KEYSTORE_TYPE` | `PKCS12` by default, or `JKS` |
| `ANDROID_CLOUD_SYNC_ENABLED`, `ANDROID_API_BASE_URL` | Explicitly choose `true` or `false` based on the distributed app's sync configuration. When enabled, supply the approved HTTPS base URL. WebSocket auth uses `/ws` on the same origin and base path. |

Store `ANDROID_RELEASE_KEYSTORE_BASE64`, `ANDROID_RELEASE_STORE_PASSWORD`, `ANDROID_RELEASE_KEY_ALIAS`, and `ANDROID_RELEASE_KEY_PASSWORD` exclusively as `production` environment secrets. Base64 is an encoding for transport into the encrypted secret store. Keep passwords, keystores and GitHub App private keys out of Git, release assets, shell history, and chat. Use an approved secret-management setup procedure to load the credentials directly.

For the cutover, disable the legacy **Verify Production Signing** workflow through GitHub administration and audit its prior runs with secret redaction. Populate the canonical names from the same original key and approved signing inventory, confirm they are scoped only to the protected environment, and remove the four legacy `ANDROID_KEYSTORE_*` / `ANDROID_KEY_*` secrets and the superseded `MOMENTUM_SIGNING_CERT_SHA256` / `MOMENTUM_KEYSTORE_TYPE` variables once the new configuration is verified. Record the shipped APK fingerprint and complete a reviewer-approved `verify_only` dispatch before the first release. The verification uses the same key checks as release builds and does not reserve a version or publish an APK.

## Stage a draft automatically from a merge to main

Create the repository labels `release:patch`, `release:minor`, and `release:major` once. Apply exactly one to a pull request targeting `main` when the merge should produce a new APK. For example, from `1.4.2`, patch selects `1.4.3`, minor selects `1.5.0`, and major selects `2.0.0`. The production ledger allocates that version and increases the Android version code after approval. The labels are optional for changes that do not need a draft.

After **Repository checks** succeeds for the merged commit, **Request Android production draft** requests staging for that exact commit. A configured `production` reviewer other than the pull request author and merger must approve. The existing Android upgrade and release checks still apply. Staging creates a signed GitHub draft with the new version. Publication remains a separate approval and promotion.

GitHub skips automatic staging if `main` has advanced past the checked commit, a production run is active, or a draft already reserves a version. The request job reports the reason. Resolve the outstanding release through the normal review process before staging another. To request staging after a skip, rerun **Request Android production draft** while the checked commit is still the tip of `main`, or use the reviewed manual command below for the current tip.

### Keep the local APK folder current

On the laptop, run the following from the repository root with a GitHub account that can view the private draft. The command uses the Android SDK Build-Tools and a JDK. It finds the SDK through `ANDROID_HOME`, `ANDROID_SDK_ROOT`, or the default Windows SDK location. Pass `--build-tools` to point to a different Build-Tools folder.

```powershell
gh auth login
python tool/ci/sync_production_apk.py --watch
```

While this command runs, it checks every minute for a completed, approved production draft and verifies the APK and its release receipts before saving `artifacts/apk/android-v<version>/momentum.apk`. Earlier downloads stay in their versioned folders. Omit `--watch` to check once. Press Ctrl+C to stop watching. Git ignores the downloaded files.

## Stage a draft manually

An authorized operator needs GitHub access and either a browser or an authenticated GitHub CLI. In **Actions → Android production release → Run workflow**, select the default branch, enter its reviewed full commit SHA, select `stage_only`, and choose the semantic version bump. Dispatch only after approval to sign and make the draft available to authorized compatibility reviewers. The CLI equivalent is below.

```powershell
gh auth login
.\script\pro.ps1 -Commit <reviewed-default-branch-sha> -Bump patch -StageOnly
```

Review the exact commit and reservation when approving staging. Flutter and Gradle compile the unsigned APK on a runner without a deployment environment. The protected signing job checks the uploaded artifact ID, SHA-256 digests, source commit, package, reserved version, and pinned toolchain before aligning the APK and loading the existing key. The signing step removes the temporary keystore on exit. Separate steps then check alignment, signature, and the production certificate fingerprint before staging. `build-provenance.json` binds the unsigned artifact ID, unsigned APK and provenance digests, build attempt, signing run and attempt, and signed candidate identity to the ledger. The draft contains the APK, `SHA256SUMS.txt`, `release.json`, `build-provenance.json`, and release notes for authorized repository writers. Reviewers obtain the test APK from that draft and compare its SHA-256 to the ledger before installing on an authorized disposable device.

For a performance-sensitive candidate, production reviewers must verify paired profile or release measurements for the affected flows before approving promotion. Attach the sanitized raw samples, tested commit and device, fixture and network settings, median and p95, and correctness checks to the release evidence. [Performance qualification and reproduction commands](PHASE_08_PERFORMANCE.md)

Follow the [production release checklist](PRODUCTION_RELEASE_CHECKLIST.md) to archive the candidate's qualification artifacts and prepare the protected receipts while the candidate commit is the `main` tip. Independently review the source reports before setting `ANDROID_HISTORICAL_UPGRADE_EVIDENCE` and `ANDROID_RELEASE_QUALIFICATION`. Dispatch promotion with the exact staged commit and both `stage_only` and `verify_only` clear. Obtain explicit owner approval for that deployment. The CLI equivalent is below.

```powershell
.\script\pro.ps1 -Commit <reviewed-default-branch-sha>
```

Promotion compares the GitHub asset digest to the staged ledger receipt and verifies the original successful staging run. It downloads and verifies every qualification source report and its independent approval before publishing the draft with the historical and qualification receipts. Verify the published APK against its `SHA256SUMS.txt` before distribution. The verified fingerprint, commit, and version are recorded in `release.json`.

One production operation runs at a time. A failed run retains any reservation it obtained. Retry the same workflow run to reuse the original commit, version, and complete staged candidate. Recover a missing staged draft from the exact verified bytes before resuming promotion. A new reservation requires the current default-branch tip. After the qualification artifacts are archived, promotion can target the original staged commit while it remains an ancestor of protected `main`. If the reserved commit cannot ship, a reviewer can authorize staging a new default-branch commit with `supersede_commit` set to exactly the pending commit being abandoned. Its version code stays consumed. Use the same procedure for a rollback, publishing the required code as a new higher-version release with a compatible database reader.

The original attempt recorded in `build-provenance.json` must finish successfully. If that attempt failed after recording the staged bytes, use the reviewed supersede procedure for a new candidate. A later attempt that only rechecks the draft cannot replace its original provenance.

The disposable signing regression requires a JDK, Bash, Android build-tools `36.0.0`, and the Android 36 platform. On Windows with Git Bash on `PATH`, use the following command.

```powershell
python tool/ci/test_android_signing.py --build-tools "$env:ANDROID_HOME/build-tools/36.0.0" --platform-jar "$env:ANDROID_HOME/platforms/android-36/android.jar"
```

Run the same regression on a Linux runner with the installed Android SDK.

```bash
python tool/ci/test_android_signing.py --build-tools "$ANDROID_HOME/build-tools/36.0.0" --platform-jar "$ANDROID_HOME/platforms/android-36/android.jar"
```

## Signing backup and recovery

Keep at least two encrypted custody copies of the original key, including an offline copy under controlled access. Store unlock credentials separately in the approved secret manager. Record the alias, type, public fingerprint, distribution channel, backup location, and authorized custodians in the private inventory.

Rehearse recovery in a restricted temporary environment. Restore a copy, derive the public certificate with `keytool -exportcert`, and compare the DER file's SHA-256 against the distribution baseline. Verify a disposable signed fixture against the same fingerprint if the signing policy allows it. Remove temporary material using the custodian's approved disposal process. Recover GitHub signing secrets from this verified copy when needed. If a backup fails validation or the original key cannot be restored, suspend production signing and follow the distribution provider's approved key recovery or rotation process.

## Upgrade acceptance

The [Android upgrade QA workflow](../.github/workflows/android-upgrade-qa.yml) builds three versions on independent runners from the selected source and tests A → B → C and A → C with a disposable certificate. Staging and promotion require that workflow to pass. Promotion also requires reviewed test evidence for actual shipped APKs and the exact production candidate.

Archive previously distributed APKs and their package, code, certificate and checksums. Rehearse consecutive releases and a direct upgrade from the oldest supported release on disposable Android emulators with synthetic tasks, subtasks, Magic Todo, journals, productivity records, rewards, instructions, settings, attachments, and pending sync operations. Compare stable IDs, counts, contents and attachment bytes after each cold launch. Exercise a sync-disabled intermediate build and reconnect to a staging account. Use `adb install -r` so the test stays in the same app sandbox. Follow the [storage recovery procedure](STORAGE_UPGRADE_AND_ROLLBACK.md) if any fixture changes unexpectedly.

### Historical evidence format

Review provenance, each APK identity report, before-and-after manifests, and the sanitized test reports before setting the protected environment variable. Archive those reports in the approved release evidence store and include the historical receipt in the candidate's historical-upgrades source report. Each scenario's `report_sha256` is calculated over its source case object serialized with Python's `json.dumps(case, sort_keys=True, indent=2)`, followed by a newline and encoded as UTF-8. The intake and promotion workflows check those hashes against the source case contents. Include only synthetic test fixtures and public release metadata in the published receipt.

| JSON field | Required value |
|---|---|
| `schema` | `1` |
| `kind` | `historical-production` |
| `candidate` | The exact JSON object from the draft's `release.json` |
| `historical_apks` | Array of trusted production APK identity reports in increasing `version_code` order. Each also needs integer `schema_version` and a sanitized `provenance` reference. Include the protected baseline and prior ledger publications. The consecutive path requires at least two distributed APKs. |
| `scenarios` | Object keyed by every scenario name below. Each value has `source_apk_sha256` in installation order, `passed` set to `true`, `cold_restarts` of at least `2`, equal `before_data_sha256` and `after_data_sha256`, and `report_sha256` for the archived sanitized report. |

Compute the data hashes over complete canonical user-data manifests, including all logical values, stable IDs, relationships, pending synchronization operations, and attachment checksums. Record physical schema versions separately in the test reports so supported schema changes can be reviewed while verifying logical equality. Each report also identifies the device or emulator API, checkpoint results, and final candidate digest.

| Scenario | Historical APKs installed before the candidate |
|---|---|
| `oldest-to-candidate` | Oldest supported in the inventory |
| `previous-to-candidate` | Most recent production release |
| `consecutive` | Two most recent production releases in order |
| `skipped` | Second-most recent production release |
| `offline` | Most recent release, then upgrade while offline |
| `pending-sync` | Most recent release seeded with pending changes |
| `large-with-attachments` | Most recent release seeded with a large fixture and attachments |
| `interrupted-restart` | Most recent release followed by a candidate migration interruption and verified recovery |
| `staging-sync` | Most recent release with verified compatibility against the isolated staging backend |
| `low-storage` | Most recent release with a controlled storage failure and verified retry |
| `incompatible-signing` | Most recent release with a disposable wrong-signer update attempt and verified rejection |
| `incompatible-package` | Most recent release with a disposable incompatible package and verified sandbox isolation |
| `direct-<version_code>` | Every additional supported inventory APK without an `oldest-to-candidate`, `previous-to-candidate`, or `skipped` direct path |

Follow the [historical APK qualification procedure](STORAGE_UPGRADE_AND_ROLLBACK.md#historical-apk-qualification) to generate the candidate-bound receipt from an isolated emulator and synthetic data.
