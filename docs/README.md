# Momentum documentation

## Use the app

- [Navigation](guides/navigation.md) covers Today, Plan, Progress, More, and how to find tasks, routines, and settings.
- [Local Web](guides/local-web.md) covers pairing an Android phone or emulator with a browser, what the dashboard shares, and how to troubleshoot a connection.
- [Offline voice tasks](OFFLINE_VOICE.md) explains supported devices, example commands, and how to review a task before saving.
- [Theme palettes](guides/theme-palettes.md) lists colors, dark-mode behavior, and wallpaper mappings.

## Develop and verify

- [Run the app locally](../README.md#installation) from the Flutter checkout.
- [Technical architecture](architecture.md) explains local storage, app and browser boundaries, and bundled assets.
- [Repository checks](development/ci.md) covers CI, coverage gates, and local test commands.
- [Local QA setup](../local_testing/README.md) and [synthetic fixtures](../artifacts/README.md) explain how to use disposable app data.
- [Physical-device QA](development/physical-device-qa.md) covers device setup, manual scenarios, and evidence collection.
- [Screenshot capture](SCREENSHOTS.md) explains how to generate screenshots from the Flutter UI.
- [Dependency security](development/dependency-security.md) covers dependency locks and review checks.

## Release and recover

- [Android release runbook](operations/android-release.md) covers signing setup, staging, and upgrade acceptance.
- [Production release checklist](operations/production-release-checklist.md) defines the evidence required for a candidate.
- [Storage upgrade and rollback](operations/storage-upgrade-and-rollback.md) covers compatible updates and restoring verified snapshots.
- [Disaster recovery](operations/disaster-recovery.md) covers an isolated restore rehearsal.
- [Mobile data recovery](operations/mobile-data-recovery.md) documents the separate Momentum Recovery Android package and its supported import.

## Project history

[Browse the archive](archive/README.md) for earlier plans, implementation notes, and audit results. Those results apply to the branch, build, and test setup recorded in each report.
