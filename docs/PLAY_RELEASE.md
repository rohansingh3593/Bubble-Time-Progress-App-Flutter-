# Momentum Google Play release checklist

The manual [Play workflow](../.github/workflows/play-release.yml) prepares a signed Android App Bundle for review. Google Play upload, internal rollout and public release each require an explicit owner decision. Keep the existing APK process and its signing history separate.

## Before enabling production

- [ ] Verify package ownership, the permanent application ID, publisher, support address, privacy page and distribution history. Confirm the real installation and backup status privately. Preserve the original app and all keys. Block the first upload while identity or data transfer decisions remain unresolved.
- [ ] Review [Request Android production draft](../.github/workflows/request-production-draft.yml) **before** enabling branch protection. A successful check on a protected main merge with a release label may request legacy APK staging. Keep Play-only changes free of legacy release labels. The branch requires an explicit ENABLE_LEGACY_APK_DRAFTS variable set to true to opt into automatic APK staging. Leave it unset during Play preparation.
- [ ] Protect main and develop with reviewed pull requests, approval dismissal after changes and the up-to-date GitHub Actions check `Repository quality gate`. Block bypass, deletion and force pushes. Verify reviewers can approve independently before activation. Restrict the `production` environment to protected main with required reviewers, no self-approval and no administrator bypass.
- [ ] Confirm the [legacy tag and branch rules](ANDROID_RELEASE.md). Protect `android-release-ledger` against deletion and force pushes. Restrict writes to the repository's release GitHub App using least privilege. Use the existing `ANDROID_RELEASE_APP_ID` variable and `ANDROID_RELEASE_APP_PRIVATE_KEY` production secret. Give this app repository contents write access only where required for the ledger. Keep release tags immutable and audit bypass actors.
- [ ] Check who can download Actions artifacts. Confirm restricted access and retention for the signed candidate. Treat all artifact readers as recipients of that build. Avoid public attachments and public release drafts.

## Establish package history

| Repository variable | Owner verification |
|---|---|
| `MOMENTUM_PLAY_APPLICATION_ID` | Exact eligible ID controlled by this publisher. Never register `org.momentumqa.playfixture` or use a temporary ID for a production candidate. |
| `PLAY_HISTORY` and `PLAY_BASELINE_CODE` | Use `new` and `0` only for a genuinely unused package. Use `existing` and the verified highest positive code ever distributed or uploaded under that ID across all tracks and channels otherwise. Missing evidence leaves the decision blocked. |
| `PLAY_UPLOAD_SHA256` | SHA-256 of the public certificate for the approved upload key, as 64 hexadecimal characters without separators. |
| `PLAY_APP_SIGNING_SHA256` | Separate, verified public certificate fingerprint for the key used to sign Play-delivered APKs. This workflow requires distinct fingerprints. |
| `MOMENTUM_PRIVACY_URL`, `MOMENTUM_SUPPORT_EMAIL`, `MOMENTUM_PUBLISHER` | Live public HTTPS policy URL with a path, monitored support mailbox and approved publisher name. Confirm that the policy and the offline screen describe the same build. |

Store `PLAY_UPLOAD_KEYSTORE_BASE64`, `PLAY_UPLOAD_KEYSTORE_PASSWORD`, `PLAY_UPLOAD_KEY_PASSWORD` and `PLAY_UPLOAD_KEY_ALIAS` only as production environment secrets. Base64 offers no secrecy. Retain independent protected backups. Keep secrets out of command lines, logs, artifacts, chat and Git. Never supply the Play distribution private key to the AAB signing job.

Review [Play App Signing](https://developer.android.com/studio/publish/app-signing) with the owner. For an existing ID compare the delivered signer with the installed APK or a verified signing lineage. A new upload key does not repair lost sideload signing continuity. For a new listing establish the distribution certificate through an approved signing enrollment. If the certificate is unavailable before an initial upload, stop and review enrollment with the owner. Never invent a fingerprint, fake a prior release or relax a signer check.

## Reserve, build and verify

1. Verify the exact reviewed main SHA, successful quality checks, disposable rehearsal and migration evidence. Check the package's `play/<package>.json` on `android-release-ledger` against Console history. Keep the separate legacy APK ledger intact.
2. After approval open GitHub Actions, select `play-release.yml`, select **Run workflow** on main and enter the full current commit SHA and reviewed version name. Leave `supersede_commit` empty for normal runs. Review the requested package, version and next code before approving reservation. Refuse any code at or below a previously used code.
3. Before signing, verify the unsigned artifact digest, source SHA, reserved code, bundle manifest, native libraries and test results. Review each protected approval, including the ledger update. Do not approve a build with skipped required checks.
4. Only a successful run with a matching recorded receipt is eligible for handoff. Quarantine any artifact from an interrupted or failed run, even if signing succeeded. Download `internal-play-candidate-<attempt>` from the completed run. Verify the AAB SHA-256 against the recorded digest and compare package ID, version name, code, commit and signer with the approved metadata. In Windows PowerShell use `Get-FileHash -Algorithm SHA256 -LiteralPath $BundlePath` on the extracted AAB. Keep a private receipt with the exact build, checks, approvals and destination track.

If a job fails, inspect the ledger, run attempts and Play Console before retrying. Reuse a pending reservation only for its exact source and version. If signing succeeded but recording failed, reconcile the exact signed bytes before further action. If the tip advanced after a failed attempt, an owner may approve `supersede_commit` with the exact previous pending SHA. Retain the history and retire its code. Never edit the ledger backward or reuse codes for different content. If Console accepted an upload despite a timeout, select that existing bundle instead of uploading a replacement.

## Manual internal testing only

1. With separate upload approval, sign in to the correct publisher account and open the approved app. In **Test and release → Testing → Internal testing → Testers**, select the approved tester list, set the feedback channel and save. Use synthetic data on dedicated test devices.
2. In **Internal testing → Releases**, select **Create new release**. Confirm Play App Signing settings. Upload the verified signed AAB, confirm the ID and version, add release notes and save. Resolve validation errors, device exclusions or signing discrepancies before continuing.
3. Review the [release](https://support.google.com/googleplay/android-developer/answer/9859348?hl=en) and confirm that the destination is internal testing. Obtain rollout approval before starting the internal rollout. Provide the [opt-in link](https://support.google.com/googleplay/android-developer/answer/9845334?hl=en) only to authorized testers.
4. Verify the installed signing certificate, fresh offline startup and device compatibility. Seed synthetic records and attachments. Repeat with a higher-code internal release and verify a Play update preserves all records after restart. Record pre-launch findings and actual supported devices. Never substitute internal testing for any mandatory closed test.
5. If a regression appears, halt affected distribution where available, preserve existing installations and evidence, then ship a reviewed higher-code repair that can read all affected schemas. Rehearse the recovery and verify data integrity first. Never downgrade, clear user storage or reinstall to simulate a successful update. Keep public rollout blocked pending independent approval.
