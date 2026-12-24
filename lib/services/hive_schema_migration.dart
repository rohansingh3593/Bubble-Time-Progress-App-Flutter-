import 'package:hive/hive.dart';

import '../models/task_model.dart';
import '../models/task_step.dart';
import '../utils/entity_id.dart';
import '../utils/task_time_utils.dart';
import 'hive_migration_backup.dart';
import 'recovery_import_journal.dart';

const currentHiveSchemaVersion = 5;
const _schemaVersionKey = '__meta_schema_version__';
const legacyCloudConflictsKey = '__meta_legacy_cloud_conflicts__';
const hiveCategoriesKey = '__meta_categories__';
const hiveDelegatesKey = '__meta_delegates__';

DateTime? parseHiveTaskBucket(String key) =>
    key.startsWith('__') ? null : DateTime.tryParse(key);

Iterable<String> hiveTaskBucketKeys(Box<List> box) => box.keys
    .whereType<String>()
    .where((key) => parseHiveTaskBucket(key) != null);

Set<String> readLegacyCloudConflicts(Box<List> box) =>
    (box.get(legacyCloudConflictsKey) ?? []).cast<String>().toSet();

/// Upgrades an already-open box. Initialization owns opening and closing it.
Future<void> migrateHiveSchema(
  Box<List> box, {
  required Future<void> Function() recoverPendingTaskMove,
}) async {
  final storedVersion = _readStoredSchemaVersion(box);
  if (storedVersion > currentHiveSchemaVersion || storedVersion < 0) {
    throw const HiveSchemaVersionException();
  }
  for (final key in hiveTaskBucketKeys(box)) {
    if (box.get(key)!.any((record) => record is! Task)) {
      throw const HiveMigrationException(
          'A task record has an unsupported format. Keep the database and use the storage recovery guide.');
    }
  }
  if (storedVersion == currentHiveSchemaVersion) {
    await recoverInterruptedImport(box);
    return;
  }

  await backupBeforeMigration(box, storedVersion);
  await recoverInterruptedImport(box);
  await recoverPendingTaskMove();
  if (storedVersion < 1) {
    await _migrateToV1(box);
  }

  if (storedVersion < 4) {
    await _migrateTaskIdentityAndSteps(box,
        generateLegacyAlias: storedVersion < 3);
    // Drop superseded type-1 frames once the live records and backup are safe.
    await box.compact();
  }
  await box.put(_schemaVersionKey, <int>[currentHiveSchemaVersion]);
  await box.flush();
}

/// Writes every legacy date list before the version marker. A retry preserves
/// IDs already written, and the original descriptions are never discarded.
Future<void> _migrateTaskIdentityAndSteps(Box<List> box,
    {required bool generateLegacyAlias}) async {
  final dateKeys = hiveTaskBucketKeys(box).toList();
  final reserved = <String, Set<String>>{};
  final originalIds = <String>{};
  final originalStepIds = <String>{};
  String? aliasFor(Task task) =>
      task.legacyCloudId ??
      (generateLegacyAlias ? _legacyTaskAlias(task) : null);
  for (final key in dateKeys) {
    for (final task in box.get(key)!.cast<Task>()) {
      originalIds.add(task.id);
      originalStepIds.addAll(taskSteps(task).map((step) => step.id));
      (reserved[aliasFor(task) ?? task.id] ??= {}).add(task.id);
    }
  }
  final conflicts = readLegacyCloudConflicts(box);
  conflicts.addAll(reserved.entries
      .where((entry) => entry.value.length > 1)
      .map((e) => e.key));
  if (conflicts.isNotEmpty) {
    await box.put(legacyCloudConflictsKey, conflicts.toList());
    await box.flush();
  }
  final taskIds = <String>{};
  final stepIds = <String>{};
  final remoteIds = <String>{};
  for (final key in dateKeys) {
    final records = box.get(key)!.cast<Task>();
    final migrated = <Task>[];
    for (final task in records) {
      var id = task.id;
      if (!taskIds.add(id)) {
        do {
          id = newEntityId();
        } while (originalIds.contains(id) || !taskIds.add(id));
      }
      var alias = aliasFor(task);
      if (conflicts.contains(alias) || id != task.id) alias = null;
      if (conflicts.contains(alias ?? id) ||
          remoteIds.contains(alias ?? id) ||
          (alias == null &&
              (reserved[id]?.any((owner) => owner != task.id) ?? false))) {
        var separateKey = 'resolved:$id';
        while (reserved.containsKey(separateKey) ||
            conflicts.contains(separateKey) ||
            remoteIds.contains(separateKey)) {
          separateKey = 'resolved:$separateKey';
        }
        alias = separateKey;
      }
      // Keep a repaired mapping explicit while a pre-v3 migration can retry.
      if (generateLegacyAlias && alias == null) alias = id;
      remoteIds.add(alias ?? id);
      final steps = <TaskStep>[];
      final firstStepId = <String, String>{};
      for (final step in taskSteps(task)) {
        var stepId = step.id;
        if (!stepIds.add(stepId)) {
          do {
            stepId = newEntityId();
          } while (originalStepIds.contains(stepId) || !stepIds.add(stepId));
        }
        firstStepId.putIfAbsent(step.id, () => stepId);
        steps.add(step.copyWith(id: stepId));
      }
      migrated.add(task.copyWith(
        id: id,
        steps: [
          for (final step in steps)
            step.copyWith(parentId: firstStepId[step.parentId]),
        ],
        legacyCloudId: alias,
        clearLegacyCloudId: alias == null,
      ));
    }
    await box.put(key, migrated);
  }
  await box.flush();
}

// Older databases used title-based aliases. Preserve the same mappings during
// their existing schema upgrade so stored tasks and archived metadata agree.
String _legacyTaskAlias(Task task) {
  String slug(String value) {
    final normalized = value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return normalized.isEmpty ? 'task' : normalized;
  }

  final date = task.dueDate.toIso8601String().split('T').first;
  return '$date-${slug(task.category)}-${slug(task.task)}';
}

int _readStoredSchemaVersion(Box<List> box) {
  final raw = box.get(_schemaVersionKey);
  if (raw == null) return 0;

  if (raw.isNotEmpty) {
    final value = raw.first;
    if (value is int) return value;
    if (value is String) {
      final version = int.tryParse(value);
      if (version != null) return version;
    }
  }

  throw const HiveMigrationException('The database version could not be read.');
}

Future<void> _migrateToV1(Box<List> box) async {
  final categories = (box.get(hiveCategoriesKey) ?? <String>[]).cast<String>();
  final delegates = (box.get(hiveDelegatesKey) ?? <String>[]).cast<String>();

  await box.put(hiveCategoriesKey, categories.toList());
  await box.put(hiveDelegatesKey, delegates.toList());
}
