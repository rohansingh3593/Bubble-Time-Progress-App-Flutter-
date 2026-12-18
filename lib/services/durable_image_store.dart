import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../models/user_profile.dart';

/// Image files live beside the native Hive box so they share its app-private
/// lifetime and can be included with it in backups.
class DurableImageStore {
  DurableImageStore(String boxPath)
      : directory = Directory(
            '${File(boxPath).parent.path}${Platform.pathSeparator}attachments');

  final Directory directory;
  final _legacyCopies = <String, Future<String>>{};

  Future<String> persistPickedImage(String path) async {
    final source = File(path);
    await directory.create(recursive: true);
    final staging = await directory.createTemp('pending_');
    try {
      final copy =
          await source.copy('${staging.path}${Platform.pathSeparator}image');
      final handle = await copy.open(mode: FileMode.append);
      try {
        if (await handle.length() == 0) {
          throw const FileSystemException('The selected image is empty.');
        }
        await handle.flush();
      } finally {
        await handle.close();
      }
      final digest = await sha256.bind(copy.openRead()).single;
      final destination =
          File('${directory.path}${Platform.pathSeparator}$digest');
      if (await destination.exists() &&
          await sha256.bind(destination.openRead()).single == digest) {
        return destination.path;
      }
      await copy.rename(destination.path);
      return destination.path;
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<String> recoverLegacyPath(String path) =>
      _legacyCopies.putIfAbsent(path, () async {
        if (path.isEmpty || path.contains('://')) return path;
        final source = File(path);
        if (!source.isAbsolute ||
            source.parent.path == directory.path ||
            !await source.exists()) {
          return path;
        }
        try {
          return await persistPickedImage(path);
        } on FileSystemException {
          // Preserve the old reference so a transient failure can be retried.
          debugPrint('Momentum: a legacy image could not be copied.');
          return path;
        }
      });

  Future<UserProfile> recoverProfile(UserProfile profile) async {
    final photo = await recoverLegacyPath(profile.profilePhotoPath);
    final history =
        await Future.wait(profile.photoHistory.map(recoverLegacyPath));
    return photo == profile.profilePhotoPath &&
            listEquals(history, profile.photoHistory)
        ? profile
        : profile.copyWith(profilePhotoPath: photo, photoHistory: history);
  }

  Future<List<dynamic>?> recoverGoal(List<dynamic> stored) async {
    // Update the cover, gallery and milestone paths in their persisted slots.
    // Decoding and reserializing here would discard unfamiliar legacy values.
    return _replaceFields(stored, {
      4: await _recoverPath(_field(stored, 4)),
      12: await _recoverList(
          _field(stored, 12), (row) => _recoverRowPath(row, 0)),
      13: await _recoverList(
          _field(stored, 13), (row) => _recoverRowPath(row, 4)),
    });
  }

  Future<List<dynamic>?> recoverInstruction(List<dynamic> stored) async =>
      _replaceFields(stored, {
        16: await _recoverList(_field(stored, 16), _recoverInstructionOption),
        18: await _recoverList(_field(stored, 18), _recoverPath),
        19: await _recoverPath(_field(stored, 19)),
      });

  Future<List<dynamic>?> _recoverInstructionOption(Object? option) async {
    if (option is! List) return null;
    return _replaceFields(option, {
      6: await _recoverList(_field(option, 6), _recoverPath),
      7: await _recoverPath(_field(option, 7)),
    });
  }

  Future<List<dynamic>?> _recoverRowPath(Object? row, int field) async {
    if (row is! List) return null;
    return _replaceFields(row, {field: await _recoverPath(_field(row, field))});
  }

  Future<List<dynamic>?> _recoverList(
      Object? value, Future<Object?> Function(Object?) recover) async {
    if (value is! List) return null;
    final updates = <int, Object?>{};
    for (final (index, item) in value.indexed) {
      final recovered = await recover(item);
      if (recovered != null) updates[index] = recovered;
    }
    return _replaceFields(value, updates);
  }

  Future<String?> _recoverPath(Object? path) async {
    if (path is! String) return null;
    final recovered = await recoverLegacyPath(path);
    return recovered == path ? null : recovered;
  }

  Object? _field(List<dynamic> row, int field) =>
      row.length > field ? row[field] : null;

  List<dynamic>? _replaceFields(List<dynamic> row, Map<int, Object?> values) {
    List<dynamic>? copy;
    for (final entry in values.entries) {
      if (entry.value != null) {
        (copy ??= List<dynamic>.of(row))[entry.key] = entry.value;
      }
    }
    return copy;
  }
}
