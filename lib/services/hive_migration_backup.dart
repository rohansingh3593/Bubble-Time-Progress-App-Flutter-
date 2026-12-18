import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../models/task_model.dart';
import 'api_client.dart';

class HiveMigrationException implements Exception {
  const HiveMigrationException(this.message);

  final String message;
}

class HiveSchemaVersionException extends HiveMigrationException {
  const HiveSchemaVersionException()
      : super(
            'This database requires a compatible Momentum version. Keep your app data and open it with that version.');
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
  await _backupFile(path, '$path.before-attachments-v1.backup');
}

Future<void> _backupFile(String path, String backupPath) async {
  final original = File(path);
  final backup = File(backupPath);
  if (await backup.exists()) return; // Only verified copies are renamed here.

  final pending = await original.copy('${backup.path}.pending');
  final output = await pending.open(mode: FileMode.append);
  try {
    await output.flush();
  } finally {
    await output.close();
  }
  final sourceReader = await original.open();
  try {
    final backupReader = await pending.open();
    try {
      if (await sourceReader.length() != await backupReader.length()) {
        throw const HiveMigrationException(
            'The database backup is incomplete.');
      }
      while (true) {
        final bytes = await sourceReader.read(64 * 1024);
        if (bytes.isEmpty) break;
        if (!listEquals(bytes, await backupReader.read(bytes.length))) {
          throw const HiveMigrationException(
              'The database backup could not be verified.');
        }
      }
    } finally {
      await backupReader.close();
    }
  } finally {
    await sourceReader.close();
  }
  await pending.rename(backup.path);
}

Future<void> _backupIndexedDb(Box<List> source, int schema) async {
  final name = '${source.name}_before_schema_$schema';
  const completeKey = '__momentum_backup_verified__';
  var backup = await Hive.openBox<List>(name, crashRecovery: false);
  try {
    if (backup.containsKey(completeKey)) return;
    final entries = source.toMap();
    await backup.putAll(entries);
    await backup.flush();
    await backup.close();
    backup = await Hive.openBox<List>(name, crashRecovery: false);
    if (backup.length != entries.length ||
        entries.entries.any((entry) =>
            _encode(entry.value) != _encode(backup.get(entry.key)))) {
      throw const HiveMigrationException(
          'The browser database backup could not be verified.');
    }
    await backup.put(completeKey, [schema]);
    await backup.flush();
  } finally {
    if (backup.isOpen) await backup.close();
  }
}

String _encode(Object? value) => jsonEncode(value, toEncodable: (item) {
      return switch (item) {
        Task task => ApiClient.taskToPayload(task),
        DateTime date => date.toIso8601String(),
        _ => throw JsonUnsupportedObjectError(item),
      };
    });
