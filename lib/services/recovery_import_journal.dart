import 'package:hive/hive.dart';

import 'hive_migration_backup.dart';
import 'hive_persistence_value.dart';

const _journalKey = '__recovery_import_intent_v1__';

Future<void> applyRecoveryImport(
    Box<List> box, Map<String, List> writes) async {
  // The before/after images must be durable before the first import write.
  await box.put(_journalKey, [
    for (final entry in writes.entries)
      [entry.key, box.get(entry.key), entry.value],
  ]);
  try {
    await box.flush();
    await box.putAll(writes);
    await box.flush();
    for (final entry in writes.entries) {
      if (!sameHivePersistenceValue(box.get(entry.key), entry.value)) {
        throw const HiveMigrationException('Restored records did not match.');
      }
    }
  } catch (_) {
    await recoverInterruptedImport(box);
    rethrow;
  }

  // Removing the journal commits a fully flushed import.
  await box.delete(_journalKey);
  await box.flush();
}

Future<void> recoverInterruptedImport(Box<List> box) async {
  final journal = box.get(_journalKey);
  if (journal == null) return;
  const conflict = HiveMigrationException(
      'An interrupted recovery import could not be rolled back safely. Keep this database and its attachments, then use the storage recovery guide.');
  final restore = <String, List>{};
  final remove = <String>{};
  if (journal.isEmpty) throw conflict;
  for (final entry in journal) {
    if (entry is! List || entry.length != 3) throw conflict;
    final [key, before, after] = entry;
    if (key is! String ||
        key == _journalKey ||
        before != null && before is! List ||
        after is! List ||
        restore.containsKey(key) ||
        remove.contains(key)) {
      throw conflict;
    }
    final current = box.get(key);
    if (!sameHivePersistenceValue(current, before) &&
        !sameHivePersistenceValue(current, after)) {
      throw conflict;
    }
    if (before is List) {
      restore[key] = before;
    } else {
      remove.add(key);
    }
  }
  if (restore.isNotEmpty) await box.putAll(restore);
  for (final key in remove) {
    await box.delete(key);
  }
  await box.flush();
  await box.delete(_journalKey);
  await box.flush();
}
