# Momentum · Google Play submission draft

## Listing

| Field | Proposal |
|---|---|
| App name | Momentum |
| Category | Productivity |
| Short description | Plan your day, track routines and keep a journal, even when you’re offline. |
| Support | Owner to confirm the monitored listing address and publisher name. |
| Privacy | Publish and verify the [policy draft](privacy.html) on the owner's HTTPS site. Use the same address in Settings and Play Console. |

## Full description

See what you want to get done today, then break a task into steps you can finish one at a time. Move a task when plans change or set it to repeat for a routine you want to keep.

Use the calendar to look ahead. Add a note or a photo to your journal, check in with your mood and energy, and look back at progress over time. Choose the colors and type size that work for you.

You can start planning without an account or internet connection. Type a task or use optional on-device voice input. You can keep typing if microphone access is off.

Changing Android devices? Create two encrypted backups, store the recovery key separately and verify the files before restoring to an empty planner. Keep your original device and records until you have checked the new copy. Android system backup and device transfer depend on your device settings.

## Release notes for internal testers

Try planning offline, changing a task date and checking progress after closing and reopening Momentum. Test encrypted backup and restore with sample data on a separate empty planner. Report missing entries, images or layout problems with the app version and Android version. Never send us your records, backup files or recovery key.

## Artwork and previews

The Play checks assemble the review artifact `momentum-store-preview`. The 512 × 512 PNG reuses the project's matching green M artwork from [the existing icon set](../../macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_512.png). Check the pre-rounded artwork under Play's launcher mask. The [1024 × 500 feature graphic](feature.jpg) is a new illustration for the store only. It does not replace any wallpaper or launcher resource.

The three portrait PNGs show Today, Plan and Progress. The capture harness renders actual Flutter screens on a 400 × 800 logical viewport at 3× using the repository's synthetic fixture and fonts. They are previews. Confirm typography, navigation, visible features and dates against the approved signed build. Replace any inaccurate frame with a capture from the corresponding Play test build. Collect separate tablet and foldable previews before promoting those layouts.

## Owner decisions before any submission

1. Confirm developer account type, identity verification, any required Android device verification, package registration and Play App Signing. Check that listing name, branding rights, publisher and support contact match the account.
2. Complete [privacy and app content review](../PLAY_PRIVACY.md), including app access, ads, target audience, content rating, health and any applicable financial or AI declarations. Recheck permissions and SDK behavior in the exact uploaded build.
3. Follow the [internal-track procedure](../PLAY_RELEASE.md) only with upload approval. Inspect Device catalog for the actual version. Record the count and causes of exclusions for OS, CPU, hardware, screen size and graphics. Correct unintended filters and triage every pre-launch crash, accessibility warning and ANR before expanding testing.
4. Check the account's [testing requirements](https://support.google.com/googleplay/android-developer/answer/14151465?hl=en). For an applicable personal account created after 13 November 2023, keep at least 12 testers opted in continuously for 14 days of closed testing. Recruit a mix of devices and accessibility needs. Record real usage, feedback, the fixes made and retest results before applying for production access.
5. Confirm whether the app should be free or paid before first publication. Choose approved countries and regions separately from technical device eligibility. Select public distribution only after approval. No pricing, country, tester enrollment, release submission or rollout is authorized by this draft.

Review [store preview requirements](https://support.google.com/googleplay/android-developer/answer/9866151?hl=en) and [device targeting](https://support.google.com/googleplay/android-developer/answer/7353455?hl=en) against the live Console. Store approval and broad device compatibility remain unverified.
