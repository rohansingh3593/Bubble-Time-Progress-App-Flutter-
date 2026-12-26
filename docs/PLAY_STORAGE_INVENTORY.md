# Momentum Android storage inventory

Phase 1 source inspection at `fa661bc2fd08721cf3dd184d3af73f5320f99338`. This describes the reviewed code. The installed app's version, signing certificate, storage schema, export capability and backup contents remain unverified. Keep that installation and all existing data in place.

## Storage boundaries

- [Startup](../lib/main.dart) initializes Hive in the application documents directory. [HiveService](../lib/services/hive_service.dart) opens one live `Box<List>` named `tasksBox`. Android's private root contains `app_flutter/tasksbox.hive` and the sibling `app_flutter/attachments/` directory. The production, recovery and QA packages each have their own private storage. Android user and work profiles are separate too.
- [Android backup rules](../android/app/src/main/res/xml/backup_rules.xml) and [extraction rules](../android/app/src/main/res/xml/data_extraction_rules.xml) include the main file and attachments. These declarations do not verify any particular backup or guarantee cross-package recovery. The [manual recovery workflow](MOBILE_DATA_RECOVERY.md) uses reviewed screen contents. It may omit step data, original IDs, hidden fields, images and balances. Some sections remain archived rather than becoming live records.
- The planner stores preferences in Hive. The reviewed app has no separate shared-preferences or SQL store for those records. The Local Web dashboard uses the phone's box. Standalone Flutter Web IndexedDB boxes belong to a separate browser origin.
- The application support directory contains a rebuildable speech-model cache at `offline_voice/base-<version>/` and an optional user-imported `magic-todo.gguf`. Neither carries planner records. Retain the original model file privately for reimport if needed. Exclude model caches, partially downloaded files, pairing credentials, debug output, signing files, lock files and stale migration backups from portable user archives.

## What must survive a transfer

In the following table, `*` represents the key suffix. Preserve every logical row, including empty lists, archived data, ordering and unrecognized fields. Display getters can hide or derive values. Keep the original day bucket even when timestamps decode in a different time zone.

| Keys | Data |
|---|---|
| `YYYY-MM-DD` | Ordered list of stored tasks, including completed tasks, recurring records and nested steps. A title is never a unique identifier. |
| `__journal__*`, `__draft_journal_*`, `__journey__*` | Journal entries, unsaved journal text and mood, manual and automatic journey entries. |
| `__dashboard_day__*`, `__meta_dashboard_focus__` | Water, mood, energy and daily note. Focus duration, remaining time, nullable deadline and revision. |
| `__meta_magic_focus__`, `__meta_magic_input__` | Task and item IDs, elapsed time, skipped IDs, checkpoint and saved draft input. This checkpoint is independent from the dashboard timer. |
| `__instruction__*`, `__productivity_snapshot__*` | Active and archived rules, selected options and history, daily scores and streak data. Preserve dirty markers until reconciliation. |
| `__reward_ledger__*`, `__reward_goal__*` | Funding and ledger entries, amounts, balances, goals, milestones, galleries and history. |
| `__motivation_mottos__`, `__motivation_motto_settings__` | Saved motto list and reminder settings. |
| `__meta_user_profile__`, `__meta_username__`, `__meta_categories__`, `__meta_delegates__` | User profile, legacy display name, user-defined categories and delegates. |
| `__start_screen__`, `__meta_dashboard_*`, `__meta_app_font_*`, `__meta_follow_system_theme__`, `__meta_auto_day_night__`, `__meta_adaptive_colors__` | Start page, theme, palette, layout, animation type and speed, chart and icon styles, font settings and appearance flags. |
| `__meta_schema_version__`, `__meta_legacy_cloud_conflicts__`, `__recovery_reviewed_sections_v1__` | Schema, preserved conflict identities and previously reviewed recovery sections where present. |

### Hive type and field IDs

| Type | Numeric field order |
|---|---|
| [0 · Task](../lib/models/task_adapter.dart) | 0 task, 1 done, 2 description, 3 dueDate, 4 priority, 5 status, 6 category, 7 delegatedTo, 8 repeatTask, 9 repeatFrequency, 10 urgent, 11 important, 12 estimatedMinutes, 13 hourSlot, 14 colorValue, 15 routineEnabled, 16 id, 17 steps, 18 legacyCloudId, 19 recurringSeriesId, 20 magicEstimate |
| [1 · TaskStep](../lib/models/task_step.g.dart) | 0 id, 1 name, 2 description, 3 status, 4 minutes, 5 urgent, 6 important, 7 actualMinutes, 8 completedAt, 9 parentId |

[Schema migration](../lib/services/hive_schema_migration.dart) treats an absent version as 0. Version 1 initialized category and delegate rows. Schema 3 can contain type-1 steps. Current writes use step maps, introduced in schema 4. Preserve both readers. Migration from versions below 4 repairs task and step identities and relationships. Version 5 is the reviewed current schema. Reject unreadable or newer formats. Never downgrade a live box.

### Image references

The following zero-based list positions are defined by the stored models. Each `[]` means every element. Include image references held only in historical selections.

| Record | Positions |
|---|---|
| Profile | `[7]`, `[8][]` |
| Journey | `[7]` |
| Reward goal | `[4]`, `[12][][0]`, `[13][][4]` |
| Instruction rule | `[18][]`, `[19]`, `[16][][6][]`, `[16][][7]` |
| Instruction history's selected options | `[12][][12][][6][]`, `[12][][12][][7]` |

[DurableImageStore](../lib/services/durable_image_store.dart) names managed images by lowercase SHA-256. Older rows may have absolute picker paths or non-file links. Resolve legacy local files only on the trusted source. Treat unavailable files as incomplete recovery. Preserve external links as metadata without fetching them. On import, derive paths from verified digests inside the target attachments directory. Never follow archive-supplied absolute paths or symlinks. Compare attachment contents, sizes and logical references after relocation.

## Migration safeguards

1. Normal initialization can modify data. It recovers interrupted imports, pending task moves and reward funding, migrates attachments and refreshes missing productivity entries. A legacy export-only build must account for this before invoking startup.
2. Quiesce editing, Local Web and timer saves. Drain queued and direct writes and flush the box. Require a consistent snapshot. Refuse unresolved `__pending_task_move__`, `__meta_pending_reward_funding__` or `__recovery_import_intent_v1__` records. Reconcile `__meta_dirty_productivity__*` markers. Never silently delete pending operations.
3. [Migration safeguards](../lib/services/hive_migration_backup.dart) preserve pre-schema and pre-attachment snapshots with checksums. A missing active file with leftover attachments, snapshots or compacted files needs recovery review. Keep the original files and avoid automatic empty initialization.
4. Restore into an isolated target and compare all keys, ordered values, numeric types, timestamps at Hive precision, task/step IDs, parent links and attachments. Use [persistence comparisons](../lib/services/hive_persistence_value.dart) with normalized image locations. Reopen twice, verify a new edit persists, and repeat the transfer without creating duplicates. Keep all identifiers and digests of actual user data private.
