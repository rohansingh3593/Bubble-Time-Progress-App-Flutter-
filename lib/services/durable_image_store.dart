import 'dart:io';

import 'package:crypto/crypto.dart';

import 'recovery_diagnostics.dart';

enum AttachmentIssue { missing, invalid, verification }

class AttachmentCopyException extends FileSystemException {
  AttachmentCopyException(this.issue)
      : super(switch (issue) {
          AttachmentIssue.missing =>
            'This image file is missing. Choose it again.',
          AttachmentIssue.invalid =>
            'This image file is empty. Choose another image.',
          AttachmentIssue.verification =>
            'An attachment failed verification. Keep the original and choose another image.',
        });

  final AttachmentIssue issue;
}

/// Image files live beside the native Hive box so they share its app-private
/// lifetime and can be included with it in backups.
class DurableImageStore {
  DurableImageStore(String boxPath)
      : directory = Directory(
            '${File(boxPath).parent.path}${Platform.pathSeparator}attachments');

  final Directory directory;
  final _legacyCopies = <String, Future<String>>{};
  final _unavailable = <String>{};
  static final _managedPath = RegExp(r'(?:^|/)attachments/([0-9a-f]{64})$');

  int get unavailableCount => _unavailable.length;

  Future<String> persistPickedImage(String path) => _persistImage(path);

  Future<String> _persistImage(String path, {String? expectedDigest}) async {
    final source = File(path);
    final sourceType = await FileSystemEntity.type(path);
    if (sourceType == FileSystemEntityType.notFound) {
      throw AttachmentCopyException(AttachmentIssue.missing);
    }
    if (sourceType != FileSystemEntityType.file) {
      throw const FileSystemException('The attachment path is not a file.');
    }
    if (await _entryType(directory.path) == FileSystemEntityType.notFound) {
      await directory.create(recursive: true);
    }
    if (await _entryType(directory.path) != FileSystemEntityType.directory) {
      throw const FileSystemException(
          'The attachment directory is unavailable.');
    }
    final staging = await directory.createTemp('pending_');
    try {
      final copy =
          await source.copy('${staging.path}${Platform.pathSeparator}image');
      final handle = await copy.open(mode: FileMode.append);
      try {
        if (await handle.length() == 0) {
          throw AttachmentCopyException(AttachmentIssue.invalid);
        }
        await handle.flush();
      } finally {
        await handle.close();
      }
      final digest = (await sha256.bind(copy.openRead()).single).toString();
      if (expectedDigest != null && digest != expectedDigest) {
        throw AttachmentCopyException(AttachmentIssue.verification);
      }
      final destination = _attachmentFile(digest);
      if (await _entryType(destination.path) != FileSystemEntityType.notFound) {
        if (await _matchesDigest(destination, digest)) return destination.path;
        throw AttachmentCopyException(AttachmentIssue.verification);
      }
      await copy.rename(destination.path);
      return destination.path;
    } finally {
      try {
        await staging.delete(recursive: true);
      } on FileSystemException catch (error, stackTrace) {
        recordRecoveryFailure('attachment.cleanup', error, stackTrace);
      }
    }
  }

  Future<String> recoverLegacyPath(String path) =>
      _legacyCopies.putIfAbsent(path, () async {
        if (path.trim().isEmpty || path.contains('://')) return path;
        // A stored absolute path may use the source device's separators.
        // Build the lookup path solely from the validated digest.
        final digest =
            _managedPath.firstMatch(path.replaceAll('\\', '/'))?.group(1);
        try {
          final source = File(path);
          if (digest != null) {
            final destination = _attachmentFile(digest);
            if (await _matchesDigest(destination, digest)) {
              return destination.path;
            }
            if (source.isAbsolute &&
                source.parent.path != directory.path &&
                await _matchesDigest(source, digest)) {
              return await _persistImage(path, expectedDigest: digest);
            }
          } else if (source.isAbsolute && await source.exists()) {
            return await persistPickedImage(path);
          }
        } on FileSystemException catch (error, stackTrace) {
          // Report the issue without discarding the reference or source file.
          recordRecoveryFailure('attachment.recover', error, stackTrace);
        }
        _unavailable.add(digest ?? path);
        return path;
      });

  File _attachmentFile(String digest) =>
      File('${directory.path}${Platform.pathSeparator}$digest');

  Future<FileSystemEntityType> _entryType(String path) =>
      FileSystemEntity.type(path, followLinks: false);

  Future<bool> _matchesDigest(File file, String digest) async =>
      await _entryType(file.parent.path) == FileSystemEntityType.directory &&
      await _entryType(file.path) == FileSystemEntityType.file &&
      await file.length() > 0 &&
      (await sha256.bind(file.openRead()).single).toString() == digest;

  Future<List<dynamic>?> recoverProfile(List<dynamic> stored) async =>
      _replaceFields(stored, {
        7: await _recoverPath(_field(stored, 7)),
        8: await _recoverList(_field(stored, 8), _recoverPath),
      });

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
