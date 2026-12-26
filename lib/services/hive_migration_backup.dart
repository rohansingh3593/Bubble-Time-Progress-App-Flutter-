import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:hive/hive.dart';

import 'hive_indexed_db_stub.dart'
    if (dart.library.html) 'hive_indexed_db_web.dart';
import 'hive_persistence_value.dart';

class HiveMigrationException implements Exception {
  const HiveMigrationException(this.message);

  final String message;
}

class HiveSchemaVersionException extends HiveMigrationException {
  const HiveSchemaVersionException()
      : super(
            'This database requires a compatible Momentum version. Keep your app data and open it with that version.');
}

Future<void> guardNativeDatabase(String directory, String name) async {
  final root = Directory(directory);
  if (!await root.exists()) return;
  final base = '${root.path}${Platform.pathSeparator}${name.toLowerCase()}';
  final active = File('$base.hive');
  if (await active.exists() && await active.length() > 0) return;
  final compacted = File('$base.hivec');
  if (await compacted.exists() && await compacted.length() > 0) {
    // Hive can resume compaction when the active file is absent. If an
    // empty active file exists, Hive would instead discard the compacted file.
    if (!await active.exists()) return;
    throw _missingDatabase;
  }
  await for (final entry in root.list(followLinks: false)) {
    if (entry.path.startsWith('$base.hive.before-')) throw _missingDatabase;
  }
  final attachments =
      Directory('${root.path}${Platform.pathSeparator}attachments');
  if (name.toLowerCase() == 'tasksbox' &&
      await attachments.exists() &&
      await attachments.list(followLinks: false).any((entry) =>
          entry is File &&
          RegExp(r'^[0-9a-f]{64}$').hasMatch(entry.uri.pathSegments.last))) {
    throw _missingDatabase;
  }
}

const _missingDatabase = HiveMigrationException(
    'The active database is missing or empty. Keep the database and its backups, then use the storage recovery guide before retrying.');

Future<void> guardBrowserDatabase(String name, int currentSchema,
    {bool activeIsEmpty = false}) async {
  final database = name.toLowerCase();
  final List<bool> snapshots;
  try {
    if (!activeIsEmpty && await indexedDbExists(database)) return;
    snapshots = await Future.wait([
      for (var schema = 0; schema < currentSchema; schema++)
        indexedDbExists(_browserSnapshotName(database, schema)),
    ]);
  } catch (_, stackTrace) {
    Error.throwWithStackTrace(
      const HiveMigrationException(
          'Browser storage could not be checked. Check storage permissions, close other Momentum tabs, then retry with this browser profile.'),
      stackTrace,
    );
  }
  if (snapshots.contains(true)) throw _missingDatabase;
}

Future<Box<List>> openHiveWithoutCrashRecovery(String name,
    {String? path}) async {
  // Hive 2.2.3 reports failed opens both to the caller and to its internal
  // shared opening future. Join that future so a read failure is handled once.
  final boxes = await Future.wait([
    Hive.openBox<List>(name, path: path, crashRecovery: false),
    Hive.openBox<List>(name, path: path, crashRecovery: false),
  ]);
  return boxes.first;
}

/// Create a verified snapshot before any migration writes to the source box.
Future<void> backupBeforeMigration(Box<List> source, int schema) async {
  if (source.isEmpty) return;
  await source.flush();
  final path = source.path;
  if (path == null) {
    await _backupIndexedDb(source, schema);
    return;
  }
  await _backupFile(path, '$path.before-schema-$schema.backup');
}

Future<void> backupBeforeAttachmentMigration(Box<List> source) async {
  final path = source.path;
  if (path == null || source.isEmpty) return;
  await source.flush();
  final backupPath = '$path.before-attachments-v1.backup';
  final previous = File(backupPath);
  if (await previous.exists()) {
    final previousDigest = await _verifySnapshot(previous);
    final digest = await _fileDigest(File(path));
    if (previousDigest != digest) {
      // References may need repair again after a later restore. Keep the
      // earlier snapshot and verify a copy of the current source.
      await _backupFile(path, '$backupPath.$digest', sourceDigest: digest);
      return;
    }
  }
  await _backupFile(path, backupPath);
}

Future<void> _backupFile(String path, String backupPath,
    {String? sourceDigest}) async {
  final original = File(path);
  final backup = File(backupPath);
  final receipt = File('$backupPath.sha256');
  if (await backup.exists()) {
    final digest = await _verifySnapshot(backup);
    if (sourceDigest != null && digest != sourceDigest) {
      throw _unverifiedSnapshot;
    }
    if (await receipt.exists()) return;
    final currentDigest = sourceDigest ?? await _fileDigest(original);
    if (digest != currentDigest) {
      // Keep an earlier snapshot whose provenance cannot be established from
      // today's bytes. Verify a separate snapshot before changing the active DB.
      await _backupFile(path, '$backupPath.$currentDigest',
          sourceDigest: currentDigest);
      return;
    }
    await _writeSnapshotDigest(receipt, digest);
    return;
  }
  if (await receipt.exists()) throw _unverifiedSnapshot;

  final digest = sourceDigest ?? await _fileDigest(original);
  final pending = await original.copy('${backup.path}.pending');
  final output = await pending.open(mode: FileMode.append);
  try {
    await output.flush();
  } finally {
    await output.close();
  }
  if (digest != await _fileDigest(pending)) throw _unverifiedSnapshot;
  await pending.rename(backup.path);
  await _writeSnapshotDigest(receipt, digest);
}

const _unverifiedSnapshot = HiveMigrationException(
    'The database backup could not be verified. Keep the database and its backups, then use the storage recovery guide before retrying.');

Future<String> _fileDigest(File file) async =>
    (await sha256.bind(file.openRead()).single).toString();

Future<String> _verifySnapshot(File backup) async {
  final digest = await _fileDigest(backup);
  final receipt = File('${backup.path}.sha256');
  if (await receipt.exists() &&
      (await receipt.readAsString()).trim() != digest) {
    throw _unverifiedSnapshot;
  }
  return digest;
}

Future<void> _writeSnapshotDigest(File receipt, String digest) async {
  final pending = await File('${receipt.path}.pending')
      .writeAsString('$digest\n', flush: true);
  await pending.rename(receipt.path);
}

Future<void> _backupIndexedDb(Box<List> source, int schema) async {
  final name = _browserSnapshotName(source.name, schema);
  const completeKey = '__momentum_backup_verified__';
  var backup = await openHiveWithoutCrashRecovery(name);
  try {
    final entries = source.toMap();
    final marker = backup.get(completeKey);
    if (marker case [int previousSchema, String digest]) {
      final records = backup.toMap()..remove(completeKey);
      if (previousSchema != schema ||
          hivePersistenceDigest(records) != digest) {
        throw _unverifiedSnapshot;
      }
      return;
    }
    if (entries.containsKey(completeKey) ||
        (marker != null && (marker.length != 1 || marker.first != schema))) {
      throw _unverifiedSnapshot;
    }
    if (marker == null) {
      await backup.putAll(entries);
      await backup.flush();
      await backup.close();
      backup = await openHiveWithoutCrashRecovery(name);
    }
    final records = backup.toMap()..remove(completeKey);
    if (records.length != entries.length ||
        entries.entries.any((entry) =>
            !sameHivePersistenceValue(entry.value, records[entry.key]))) {
      throw _unverifiedSnapshot;
    }
    await backup.put(completeKey, [schema, hivePersistenceDigest(records)]);
    await backup.flush();
  } finally {
    if (backup.isOpen) await backup.close();
  }
}

String _browserSnapshotName(String database, int schema) =>
    '${database}_before_schema_$schema';
