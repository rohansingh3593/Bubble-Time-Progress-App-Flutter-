# Android package and signer decision

**BLOCKED** for the owner decision. No public ID, signer, Play entry, highest distributed code or successful upgrade of a real installation has been established. Do not register a package, provision or replace a key, or upload a bundle based on the fixture. The developer namespace, launcher class and source-commit metadata continue to use com.example.momentum regardless of install ID. Check the final merged provider authorities against the installed application ID.

| Variant | Application ID | Signer and path |
|---|---|---|
| safeRelease | com.example.momentum | Existing APK signing service only. Require existing distribution certificate and higher reserved code. Preserve existing installs. |
| safeDebug / safeProfile | com.example.momentum.dev / .profile | Development only. Use an explicitly selected, empty QA emulator. |
| recoveryRelease | com.example.momentum.recovery | Separate recovery signer. No access to a different app's private store. |
| upgradeRelease | com.example.momentum.upgrade | Disposable signing for synthetic A→B→C and A→C tests. |
| recovery / upgrade debug and profile | Base plus .recovery or .upgrade, then .dev or .profile | Separate development packages. Never an upgrade for a production installation. |
| playRelease with disposable mode | org.momentumqa.playfixture | Temporary upload and device signers. Never distribute it. |
| playRelease with confirmed mode | One explicit owner-approved distinct application ID | Approved upload key for AAB. Verify the separate Play app-signing certificate on Play-delivered APKs. No Play debug or profile variants. |

1. Check the [read-only inventory](PLAY_DEVICE_INVENTORY.md), trusted previous APK and Play App Integrity. Verify package registration, owned developer account, compatible signing history and maximum version code across all tracks and sideloaded builds. Keep fingerprints and account evidence private.
2. If the existing package actually qualifies for continuity, stop and review a same-ID Play configuration using the established signing history and version ledger. This separate-install flavor deliberately refuses the legacy ID. Do not rename the current APK to perform that update.
3. For a new ID, confirm ownership and availability before setting MOMENTUM_PLAY_APPLICATION_ID and MOMENTUM_PLAY_MODE=confirmed in an approved release process. No brand-specific variants. First install starts fresh. Existing users must be able to use the original app until their export and restore are verified. If a compatible exporter cannot be delivered, do not touch that installation.
4. Verify the Play-installed base split using tool/ci/verify_apk.py with --play-base, --commit, --build-name, --build-number, --apksigner and --signer-sha256 from the Play signing certificate. Check all companion splits and repeat after a higher version from internal testing. Verify persisted records and image hashes before expanding distribution. An upload signature alone cannot establish device continuity.

The current script/pro.ps1 targets only the legacy APK release. Do not run it for this review. Development test runners check the legacy IDs and the configured Play ID. Set that ID when testing after it is assigned. Use only fresh disposable test environments.
