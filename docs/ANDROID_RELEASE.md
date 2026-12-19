# Production Android releases

GitHub Actions allocates the release version, tests the selected commit, signs `com.example.momentum`, and publishes the verified APK. The in-repository `pubspec.yaml` version is used for development builds. Debug, profile, recovery, and upgrade QA builds have their own application IDs and signing inputs.

## Establish the distribution baseline

1. Obtain a verified copy of an APK already distributed through the production channel. Keep that APK and its SHA-256 with the release inventory. Account for every supported distribution channel and record the highest version code ever distributed and its version name.
2. Run `aapt dump badging shipped.apk` and `apksigner verify --print-certs shipped.apk`. Confirm the application ID is `com.example.momentum`. Record the public SHA-256 certificate fingerprint without colons. Verify the original signing key's public certificate against the shipped APK. For Play App Signing, verify the certificate on the APK installed by Play. The upload key serves a different purpose.
3. Stop the release setup if there is no trusted APK or distribution record, the package or certificate differs, or the installed app's signing key is unavailable to this distribution process. A new key cannot update existing installations unless the distribution channel and existing APK lineage support a verified key rotation. Investigate any older packages with another application ID as separate upgrade lineages.

## Configure GitHub once

Before making the credentials available, enable an active ruleset for `main` with a required pull request, at least one approval, dismissal of stale approvals, and no bypass, force pushes, or deletions. In the `production` environment, set **Selected branches and tags** with exactly one branch rule for `main`, add required reviewers, prevent self-review, and disable administrative bypass. Review workflow and release-tool changes in the pull request. The preflight job checks the effective approval rule and environment gates before the approval job can receive secrets.

Create `android-release-ledger` from a reviewed commit. Restrict ledger updates to the release GitHub App. Use a separate ruleset without bypass to block deletion and force pushes. Apply the corresponding creation and immutability rules to `android-v*` release tags.

Install a dedicated GitHub App on this repository with **Contents: Read and write**. Store its ID as the `ANDROID_RELEASE_APP_ID` environment variable and its private key as the `ANDROID_RELEASE_APP_PRIVATE_KEY` environment secret. The workflow's default `GITHUB_TOKEN` is read-only. The App writes version reservations and release receipts to `production/android-ledger.json` on the ledger branch. Keep this branch and its history when changing workflow filenames or CI runners.

Configure the following in the protected `production` environment.

| Variables | Values |
|---|---|
| `ANDROID_PRODUCTION_CERT_SHA256` | Verified 64-hex public certificate fingerprint |
| `ANDROID_BASELINE_APPLICATION_ID` | Application ID read from the verified distributed APK. The current release workflow requires `com.example.momentum`. |
| `ANDROID_BASELINE_VERSION_NAME`, `ANDROID_BASELINE_VERSION_CODE` | Verified version name and highest previously distributed code |
| `ANDROID_RELEASE_KEYSTORE_TYPE` | `PKCS12` by default, or `JKS` |
| `ANDROID_CLOUD_SYNC_ENABLED`, `ANDROID_API_BASE_URL` | Explicitly choose `true` or `false` based on the distributed app's sync configuration. When enabled, supply the approved HTTPS base URL. WebSocket auth uses `/ws` on the same origin and base path. |

Store `ANDROID_RELEASE_KEYSTORE_BASE64`, `ANDROID_RELEASE_STORE_PASSWORD`, `ANDROID_RELEASE_KEY_ALIAS`, and `ANDROID_RELEASE_KEY_PASSWORD` as protected environment secrets. Base64 is an encoding for transport into the encrypted secret store. Keep passwords, keystores and GitHub App private keys out of Git, release assets, shell history, and chat. Use an approved secret-management setup procedure to load the credentials directly.

For the cutover, disable the legacy **Verify Production Signing** workflow through GitHub administration and audit its prior runs with secret redaction. Populate the canonical names from the same original key and approved signing inventory, confirm they are scoped only to the protected environment, and remove the four legacy `ANDROID_KEYSTORE_*` / `ANDROID_KEY_*` secrets and the superseded `MOMENTUM_SIGNING_CERT_SHA256` / `MOMENTUM_KEYSTORE_TYPE` variables once the new configuration is verified. Record the shipped APK fingerprint and complete a reviewer-approved `verify_only` dispatch before the first release. The verification uses the same key checks as release builds and does not reserve a version or publish an APK.

## Release from a new computer

An authorized operator needs GitHub access and either a browser or an authenticated GitHub CLI. In **Actions → Android production release → Run workflow**, select the default branch, enter its reviewed full commit SHA, and choose the Semantic Versioning bump. The CLI equivalent is:

```powershell
gh auth login
./pro.ps1 -Commit <reviewed-default-branch-sha> -Bump patch
```

Review the exact commit and reservation when approving the deployment. The workflow verifies the pinned package certificate and generated version, and publishes the APK, `SHA256SUMS.txt`, a `release.json` receipt, and GitHub-generated release notes under the reserved tag. Download the APK and checksum from that release. Compare the APK's calculated SHA-256 with the checksum before distribution. To additionally inspect identity and version, use `aapt dump badging` and `apksigner verify --print-certs` on the downloaded APK.

One production deployment runs at a time. A failed run retains any reservation it obtained. Retry the same workflow run to reuse the original commit and version. A new reservation requires the current default-branch tip. If the reserved commit cannot ship, a reviewer can authorize a new default-branch commit with `supersede_commit` set to exactly the pending commit being abandoned. Its version code stays consumed. Use the same procedure for a rollback, publishing the required code as a new higher-version release with a compatible database reader.

## Signing backup and recovery

Keep at least two encrypted custody copies of the original key, including an offline copy under controlled access. Store unlock credentials separately in the approved secret manager. Record the alias, type, public fingerprint, distribution channel, backup location, and authorized custodians in the private inventory.

Rehearse recovery in a restricted temporary environment. Restore a copy, derive the public certificate with `keytool -exportcert`, and compare the DER file's SHA-256 against the distribution baseline. Verify a disposable signed fixture against the same fingerprint if the signing policy allows it. Remove temporary material using the custodian's approved disposal process. Recover GitHub signing secrets from this verified copy when needed. If a backup fails validation or the original key cannot be restored, suspend production signing and follow the distribution provider's approved key recovery or rotation process.

## Upgrade acceptance

The [Android upgrade QA workflow](../.github/workflows/android-upgrade-qa.yml) builds three versions on independent runners from the selected source and tests A → B → C and A → C with a disposable certificate. Production dispatch requires that workflow to pass. The production baseline still requires a rehearsal with the actual shipped APKs.

Archive previously distributed APKs and their package, code, certificate and checksums. Rehearse consecutive releases and a direct upgrade from the oldest supported release on disposable Android emulators with synthetic tasks, subtasks, Magic Todo, journals, productivity records, rewards, instructions, settings, attachments, and pending sync operations. Compare stable IDs, counts, contents and attachment bytes after each cold launch. Exercise a sync-disabled intermediate build and reconnect to a staging account. Use `adb install -r` so the test stays in the same app sandbox. Follow the [storage recovery procedure](STORAGE_UPGRADE_AND_ROLLBACK.md) if any fixture changes unexpectedly.
