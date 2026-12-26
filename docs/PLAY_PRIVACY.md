# Momentum Google Play privacy review

**Draft for the offline Play release. Publication and Console declarations are pending.** This worksheet describes the intended Play build only. Exclude development builds and any edition with Local Web enabled from this assessment. Complete a separate review if other versions with different behavior share the public listing.

## Before publishing the policy

1. Replace `[PUBLISHER_NAME]`, `[PRIVACY_EMAIL]` and `[EFFECTIVE_DATE]` in [privacy.html](play/privacy.html) and matching in-app text. Use the actual listing identity and a monitored address. Confirm support email handling, retention, deletion requests, site hosting logs and any local disclosures with the publisher. Amend the draft to reflect actual practices.
2. Publish the static HTML on a stable public HTTPS page under publisher control. Test it signed out on mobile, without an account, geographic gate, download or tracking scripts. Check the hosting service for injected analytics. Put the verified address in Play Console and provide the same policy in the app. Keep the policy readable offline.
3. Identify the release by application ID, version code, artifact hash and track. Review the delivered merged manifest, SDKs, services and all active tracks. Verify no internet permission, cleartext traffic, LAN server, pairing controls, advertising ID, analytics or remote crash reporting. Check network behavior during startup, voice input, file selection, restore and backgrounding using synthetic records.
4. Record the review date, reviewer, test evidence and final Console answers privately. Recheck the current forms before submission and repeat the review after changing libraries, permissions, backup rules, networking or the support process.

## Data safety worksheet

Proposed answers depend on verification of the final artifact and every distribution covered by this form. The working answer is **no developer collection or sharing of user data through this app** if the only transfers are the documented system operations and explicit user actions. Reassess any off-device flow under the definitions shown in the current Console. Never infer this answer from the internet permission alone.

| Information | Use and boundary to verify |
|---|---|
| Name, birthday, delegate names, photos and text | Local profile, task assignment, journal, saved instructions and images. No address book import. Camera and file providers can keep originals. |
| Health and wellness information | Water, mood, energy, reflections and related history stay in the local planner. Verify no Health Connect or remote health integration. |
| Reward amounts, balances and goals | User-entered local records. No funds transfer, bank integration or payment service identified. |
| Audio, prompts and generated text | Optional microphone stream transcribed locally in memory. Drafts and saved text persist. Optional imported model runs locally. |
| App activity and identifiers | Task IDs, timers, scores, preferences and history support local features. Inspect packaged SDKs for transmitted device IDs and diagnostics. |
| Files and copies | User-selected encrypted portable archives include records and photos. Checklist exports and clipboard contents are readable. Separate Android backup and device transfer can include the database and attachments. Verify provider behavior and disclosure. |

Do not claim all data is encrypted in transit or at rest based on portable archive encryption. There is no publisher transport to describe in this design. Confirm the current form’s applicability. The app has no account creation or publisher-hosted planner deletion service. Describe per-item controls and the separate retention of local history, exports and system backups. Never clear an existing installation to test these controls.

## Other Play declarations

| Topic | Proposed entry or decision |
|---|---|
| App access | No sign-in. Explain how reviewers can type tasks, decline microphone permission and use an empty test planner. Describe the optional model prerequisite. Never supply real backup files or keys. |
| Ads, advertising ID and payments | No ads, advertising ID use or purchases identified. Confirm against final dependencies, permissions and monetization settings. |
| Health features | Review the health declaration for mood, energy and hydration tracking. Select applicable wellness categories. Check whether the listing or UI needs additional disclosures. Avoid medical claims. |
| Financial features | Review reward logging against the current questionnaire. Explain that amounts are local tracking entries. Confirm no redemption or real-money features. |
| Permissions | Justify optional foreground microphone use. Test denial, revocation and typing. Verify photo selection, external camera and document pickers without broad storage or media access. |
| Audience and content rating | Publisher to determine intended age groups, countries and rating responses. Review journaling, local generation, imported content and sharing. No child-directed status or age rating assumed. |
| Generated content | Check the scope of local suggestions, unsafe output handling and reporting options against applicable Play rules. Resolve any gaps before distribution. |

## Code evidence

- [Data inventory](PLAY_STORAGE_INVENTORY.md), [speech](../lib/services/offline_voice_service.dart), [local generation](../lib/services/magic_local_model_native.dart) and [photo selection](../lib/services/image_attachment_picker.dart)
- [Checklist export](../lib/services/task_checklist_export.dart), [portable transfer](../lib/services/portable_backup.dart) and [Android document picker](../android/app/src/main/kotlin/com/example/momentum/BackupChannel.kt)
- [Android backup](../android/app/src/main/res/xml/backup_rules.xml) and [device transfer](../android/app/src/main/res/xml/data_extraction_rules.xml)

Consult the current [Play Data safety guidance](https://support.google.com/googleplay/android-developer/answer/10787469) and [User Data policy](https://support.google.com/googleplay/android-developer/answer/10144311) during release review.
