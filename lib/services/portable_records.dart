import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:hive/hive.dart';

import '../models/task_model.dart';
import '../models/task_step.dart';
import '../utils/entity_id.dart';
import 'hive_migration_backup.dart';
import 'hive_persistence_value.dart';
import 'hive_schema_migration.dart';

/// Plaintext payload in a private, disposable staging directory. The caller
/// authenticates/decrypts before verify and encrypts before leaving the app.
/// The live box is never renamed, closed or compacted by this class.
abstract final class PortableRecords {
  static final _hash = RegExp(r'^[a-f0-9]{64}$');
  static final _dateKey = RegExp(r'^\d{4}-\d\d-\d\d$');
  static final _meta = RegExp(r'^__[a-zA-Z0-9_]+__(?:[^/\\\x00-\x1f]+)?$');
  static const _schema = '__meta_schema_version__';
  static const _image = 'attachment:';
  static const _invalid = FormatException('Invalid or incomplete backup.');

  static File _file(Directory dir, String name) =>
      File('${dir.path}${Platform.pathSeparator}$name');

  static Future<void> _requireType(
      String path, FileSystemEntityType type) async {
    if (await FileSystemEntity.type(path, followLinks: false) != type) {
      throw _invalid;
    }
  }

  static Future<String> _checksum(File file) async {
    await _requireType(file.path, FileSystemEntityType.file);
    if (await file.length() == 0) throw _invalid;
    return (await sha256.bind(file.openRead()).single).toString();
  }

  static String digest(Map<String, List> rows) =>
      hivePersistenceDigest(SplayTreeMap<String, List>.of(rows));

  static Map<String, List> _snapshot(Box<List> box) {
    final rows = SplayTreeMap<String, List>();
    for (final entry in box.toMap().entries) {
      final key = entry.key;
      if (key is! String) throw _invalid;
      rows[key] = entry.value;
    }
    return rows;
  }

  static bool _isDay(String key) =>
      _dateKey.hasMatch(key) &&
      DateTime.tryParse(key)?.toIso8601String().split('T').first == key;

  static Map<String, Object> _inventory(
      Map<String, List> rows, String version) {
    if (version.trim().isEmpty || version.length > 128) throw _invalid;
    final marker = rows[_schema];
    if (marker == null || marker.isEmpty) throw _invalid;
    const current = currentHiveSchemaVersion;
    if (marker.length != 1 ||
        !(marker.single is int && marker.single == current ||
            marker.single == current.toString())) {
      throw _invalid;
    }
    final tasks = <String>{};
    final steps = <List<String>>[];
    for (final entry in rows.entries) {
      final key = entry.key;
      if (key.startsWith('__')) {
        if (key.startsWith('__pending_') ||
            key.startsWith('__meta_pending_') ||
            key.startsWith('__recovery_import_intent') ||
            key.startsWith('__meta_dirty_productivity__')) {
          throw const FormatException('Finish pending writes before backup.');
        }
        if (!_meta.hasMatch(key) &&
            !(key.startsWith('__draft_journal_') &&
                _isDay(key.substring('__draft_journal_'.length)))) {
          throw _invalid;
        }
        for (final prefix in const [
          '__journal__',
          '__dashboard_day__',
          '__productivity_snapshot__',
        ]) {
          if (key.startsWith(prefix) && !_isDay(key.substring(prefix.length))) {
            throw _invalid;
          }
        }
        continue;
      }
      if (!_isDay(key)) throw _invalid;
      for (final task in entry.value) {
        if (task is! Task || task.id.trim().isEmpty || !tasks.add(task.id)) {
          throw _invalid;
        }
        // A repeat occurrence may carry the same checklist as its template.
        final local = <String>{};
        final checklist = task.steps ?? const <TaskStep>[];
        for (final step in checklist) {
          if (step.id.trim().isEmpty || !local.add(step.id)) throw _invalid;
          steps.add([task.id, step.id]);
        }
        for (final step in checklist) {
          if (step.parentId != null && !local.contains(step.parentId)) {
            throw _invalid;
          }
        }
      }
    }
    return {
      'format': 1,
      'schema': currentHiveSchemaVersion,
      'appVersion': version,
      'rowCount': rows.length,
      'rowKeys': rows.keys.toList(),
      'taskCount': tasks.length,
      'taskIds': tasks.toList(),
      'stepCount': steps.length,
      'stepIds': steps,
      'rowDigest': digest(rows),
    };
  }

  /// Only image slots are interpreted as file references. Preserve all
  /// unfamiliar list positions, including historical options and metadata.
  static List _relocate(
      String key, List row, String Function(String) resolve) {
    final result = List<dynamic>.of(row);

    void field(List values, int index) {
      if (index >= values.length) return;
      final path = values[index];
      if (path == null || path == '') return;
      if (path is! String) throw _invalid;
      final uri = Uri.tryParse(path);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty) {
        return;
      }
      values[index] = resolve(path);
    }

    void each(List values, int index, void Function(List, int) visit) {
      if (index >= values.length || values[index] == null) return;
      final items = values[index];
      if (items is! List) throw _invalid;
      final copy = List<dynamic>.of(items);
      values[index] = copy;
      for (var i = 0; i < copy.length; i++) {
        visit(copy, i);
      }
    }

    List nested(List values, int i) {
      final item = values[i];
      if (item is! List) throw _invalid;
      final copy = List<dynamic>.of(item);
      values[i] = copy;
      return copy;
    }

    void option(List values, int i) {
      final item = nested(values, i);
      each(item, 6, field);
      field(item, 7);
    }

    if (key == '__meta_user_profile__') {
      field(result, 7);
      each(result, 8, field);
    } else if (key.startsWith('__journey__')) {
      field(result, 7);
    } else if (key.startsWith('__reward_goal__')) {
      field(result, 4);
      each(result, 12, (items, i) => field(nested(items, i), 0));
      each(result, 13, (items, i) => field(nested(items, i), 4));
    } else if (key.startsWith('__instruction__')) {
      each(result, 12, (items, i) => each(nested(items, i), 12, option));
      each(result, 16, option);
      each(result, 18, field);
      field(result, 19);
    }
    return result;
  }

  static Future<void> export(
      Box<List> box, Directory stage, String appVersion) async {
    await _requireType(stage.path, FileSystemEntityType.directory);
    if (box.path == null || !await stage.list().isEmpty) throw _invalid;
    await box.flush();
    final original = _snapshot(box);
    final before = digest(original);
    final source = Directory(
        '${File(box.path!).parent.path}${Platform.pathSeparator}attachments');
    final files = SplayTreeMap<String, int>();
    String normalize(String path) {
      final id = path.split(Platform.pathSeparator).last;
      if (!_hash.hasMatch(id) || _file(source, id).path != path) {
        throw const FormatException('An image is outside managed storage.');
      }
      files[id] = 0;
      return '$_image$id';
    }

    final rows = original
        .map((key, row) => MapEntry(key, _relocate(key, row, normalize)));
    final manifest = _inventory(rows, appVersion);
    if (files.isNotEmpty) {
      await _requireType(source.path, FileSystemEntityType.directory);
    }
    for (final id in files.keys.toList()) {
      final image = _file(source, id);
      await _requireType(image.path, FileSystemEntityType.file);
      final copy = await image.copy(_file(stage, id).path);
      if (await _checksum(copy) != id) throw _invalid;
      files[id] = await copy.length();
    }
    // A fresh box omits deleted records still present in historical frames.
    final temp = await stage.createTemp('write_');
    final db = _file(stage, 'records.hive');
    try {
      final name = 'backup_${newEntityId()}';
      final copy = await openHiveWithoutCrashRecovery(name, path: temp.path);
      try {
        await copy.putAll(rows);
        await copy.flush();
      } finally {
        await copy.close();
      }
      await _file(temp, '$name.hive').rename(db.path);
    } finally {
      await temp.delete(recursive: true);
    }
    manifest['databaseSha256'] = await _checksum(db);
    manifest['attachments'] = files;
    await _file(stage, 'manifest.json')
        .writeAsString(jsonEncode(manifest), flush: true);
    final decoded = await verify(stage, source);
    if (before != digest(decoded) || before != digest(_snapshot(box))) {
      throw const FormatException('Data changed during backup. Retry.');
    }
  }

  static Future<Map<String, List>> _read(
      Directory stage, File db, String checksum) async {
    final temp = await stage.createTemp('read_');
    try {
      final name = 'verify_${newEntityId()}';
      final copy = await db.copy(_file(temp, '$name.hive').path);
      if (await _checksum(copy) != checksum) throw _invalid;
      final box = await openHiveWithoutCrashRecovery(name, path: temp.path);
      try {
        return _snapshot(box);
      } finally {
        await box.close();
      }
    } finally {
      await temp.delete(recursive: true);
    }
  }

  static Future<Map<String, List>> verify(
      Directory stage, Directory targetAttachments) async {
    await _requireType(stage.path, FileSystemEntityType.directory);
    final names = <String>{};
    await for (final entry in stage.list(followLinks: false)) {
      if (entry is! File) throw _invalid;
      names.add(entry.uri.pathSegments.last);
    }
    if (!names.remove('manifest.json') || !names.remove('records.hive')) {
      throw _invalid;
    }
    final manifest = _file(stage, 'manifest.json');
    if (await manifest.length() > 32 * 1024 * 1024) throw _invalid;
    final json = jsonDecode(await manifest.readAsString());
    if (json is! Map || json['appVersion'] is! String) throw _invalid;
    final db = _file(stage, 'records.hive');
    final checksum = await _checksum(db);
    if (checksum != json['databaseSha256']) throw _invalid;
    final rows = await _read(stage, db, checksum);
    final expected = _inventory(rows, json['appVersion'] as String);
    final files = SplayTreeMap<String, int>();
    String restore(String path) {
      if (!path.startsWith(_image)) throw _invalid;
      final id = path.substring(_image.length);
      if (!_hash.hasMatch(id) || !names.contains(id)) throw _invalid;
      files[id] = 0;
      return _file(targetAttachments, id).path;
    }

    final result =
        rows.map((key, row) => MapEntry(key, _relocate(key, row, restore)));
    if (names.length != files.length) throw _invalid;
    for (final id in names) {
      final image = _file(stage, id);
      if (await _checksum(image) != id) throw _invalid;
      files[id] = await image.length();
    }
    expected['databaseSha256'] = checksum;
    expected['attachments'] = files;
    if (!sameHivePersistenceValue(expected, json)) throw _invalid;
    return result;
  }
}
