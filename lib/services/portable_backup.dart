import 'dart:io';

import 'package:flutter/services.dart';
import 'package:hive/hive.dart';
import 'package:path_provider/path_provider.dart';

import 'durable_image_store.dart';
import 'hive_persistence_value.dart';
import 'hive_schema_migration.dart';
import 'hive_service.dart';
import 'portable_records.dart';
import 'recovery_import_journal.dart';

class BackupResult {
  const BackupResult({
    required this.records,
    required this.images,
    this.alreadyRestored = false,
    this.changedDuringExport = false,
  });

  final int records;
  final int images;
  final bool alreadyRestored;
  final bool changedDuringExport;
}

/// The native picker deals only with encrypted documents. Both export copies
/// use the same immutable snapshot, even if a user edits between pickers.
class PortableBackup {
  PortableBackup(this._service, {Future<Directory> Function()? cache})
      : _cache = cache ?? getTemporaryDirectory;

  final HiveService _service;
  final Future<Directory> Function() _cache;
  static const _channel = MethodChannel('momentum/backup');
  static const _prefix = 'momentum_transfer_';
  static bool _active = false;
  static final _hex = RegExp(r'^[a-fA-F0-9]{64}$');

  Future<String> newKey() async {
    final key = await _channel.invokeMethod<String>('newKey');
    if (key == null || !_hex.hasMatch(key)) {
      throw StateError('Could not create a recovery key.');
    }
    return key;
  }

  // Never follow links or remove arbitrary cache entries. A force-stop
  // between document selection and the finally block can leave private files.
  static Future<void> cleanInterrupted(Directory cache) async {
    if (_active) return;
    await for (final entity in cache.list(followLinks: false)) {
      if (entity is Directory &&
          entity.path.split(Platform.pathSeparator).last.startsWith(_prefix)) {
        await entity.delete(recursive: true);
      }
    }
  }

  Future<BackupResult?> _transfer(
    String key,
    Future<BackupResult?> Function(Directory, Map<String, String>) action,
  ) async {
    if (_active) throw StateError('Another transfer is in progress.');
    if (!_hex.hasMatch(key)) throw const FormatException('Invalid key.');
    _active = true;
    Directory? stage;
    try {
      stage = await (await _cache()).createTemp(_prefix);
      return await action(stage, {'key': key, 'directory': stage.path});
    } on PlatformException catch (error) {
      if (error.code == 'invalid_backup') {
        throw const FormatException('Cannot authenticate this backup.');
      }
      rethrow;
    } finally {
      try {
        if (stage != null && await stage.exists()) {
          await stage.delete(recursive: true);
        }
      } finally {
        _active = false;
      }
    }
  }

  Future<BackupResult?> savePair(String key) =>
      _transfer(key, (stage, args) async {
        final version = await _channel.invokeMethod<String>('version');
        if (version == null) throw StateError('Unknown app version.');
        late final String digest;
        final summary = await _service.withTransfer((box) async {
          await PortableRecords.export(box, stage, version);
          final images = DurableImageStore(box.path!).directory;
          final restored = await PortableRecords.verify(stage, images);
          if (!_matches(box, restored) || restored.length != box.length) {
            throw const FormatException('Snapshot comparison failed.');
          }
          digest = PortableRecords.digest(restored);
          return _summary(stage, restored);
        });
        final first = await _channel.invokeMethod<String>('save', args);
        if (first == null) return null;
        final second = await _channel.invokeMethod<String>('save', args);
        if (second == null) return null;
        if (first == second) throw StateError('Select two different files.');
        // Never hold the write queue across an Android activity transition.
        // Today's tasks may have changed while the pickers were on screen.
        final latest = await _service.withTransfer((box) async =>
            PortableRecords.digest(box.toMap().cast<String, List>()));
        return BackupResult(
          records: summary.records,
          images: summary.images,
          changedDuringExport: latest != digest,
        );
      });

  Future<BackupResult?> verify(String key) => _read(key, install: false);

  Future<BackupResult?> restore(String key) => _read(key, install: true);

  Future<BackupResult?> _read(String key, {required bool install}) =>
      _transfer(key, (stage, args) async {
        if (await _channel.invokeMethod<bool>('open', args) != true) {
          return null;
        }
        return _service.withTransfer((box) async {
          final images = DurableImageStore(box.path!);
          final rows = await PortableRecords.verify(stage, images.directory);
          if (!install) return _summary(stage, rows);
          final same = _matches(box, rows) && _isFresh(box, except: rows);
          if (!same && !_isFresh(box)) {
            throw StateError('Restore requires a new, empty planner.');
          }

          // Photos are immutable and content addressed. Install them before
          // committing references. A retry can reuse an already verified blob.
          await for (final file in stage.list(followLinks: false)) {
            final name = file.uri.pathSegments.last;
            if (!_hex.hasMatch(name)) continue;
            final stored = await images.persistPickedImage(file.path);
            if (stored !=
                File(images.directory.path + Platform.pathSeparator + name)
                    .path) {
              throw const FormatException('Attachment comparison failed.');
            }
          }
          if (!same) {
            if (!_isFresh(box)) throw StateError('Planner changed.');
            await applyRecoveryImport(box, rows);
          }
          return _summary(stage, rows, already: same);
        });
      });

  static bool _matches(Box<List> box, Map<String, List> rows) =>
      rows.entries.every(
        (entry) => sameHivePersistenceValue(box.get(entry.key), entry.value),
      );

  // Hive creates empty category/delegate rows and a derived empty daily
  // snapshot at first launch. Only those exact defaults may be replaced.
  bool _isFresh(Box<List> box, {Map<String, List>? except}) {
    const prefix = '__productivity_snapshot__';
    for (final entry in box.toMap().entries) {
      final key = entry.key;
      if (except?.containsKey(key) ?? false) continue;
      if (key == '__meta_schema_version__' &&
          sameHivePersistenceValue(entry.value, [currentHiveSchemaVersion])) {
        continue;
      }
      if ((key == hiveCategoriesKey || key == hiveDelegatesKey) &&
          entry.value.isEmpty) {
        continue;
      }
      if (key is! String || !key.startsWith(prefix)) return false;
      final day = DateTime.tryParse(key.substring(prefix.length));
      if (day == null) return false;
      final empty = _service.calculateProductivitySnapshotForDate(day);
      if (empty.totalPoints != 0 ||
          !sameHivePersistenceValue(empty.toStorageList(), entry.value)) {
        return false;
      }
    }
    return true;
  }

  static Future<BackupResult> _summary(
    Directory stage,
    Map<String, List> rows, {
    bool already = false,
  }) async =>
      BackupResult(
        records: rows.length,
        images: await stage
            .list(followLinks: false)
            .where((file) => _hex.hasMatch(file.uri.pathSegments.last))
            .length,
        alreadyRestored: already,
      );
}
