import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/task_model.dart';
import 'api_client.dart';
import 'cloud_snapshot.dart';

/// Holds payloads on disk (IndexedDB on web) until the full snapshot arrives.
/// The download and application passes read one page of payloads at a time.
class CloudSnapshotStaging {
  CloudSnapshotStaging(this._rows);

  static const _maxRows = 150000;
  static const _maxBytes = 256 * 1024 * 1024;
  static const _maxPageRows = 500;
  static const _maxCursorLength = 4096;

  final LazyBox<dynamic> _rows;
  final _pageDigests = <Digest>[];
  bool _complete = false;

  Stream<Map<String, dynamic>> get records async* {
    if (!_complete) {
      throw const FormatException('The staged task snapshot is incomplete.');
    }
    for (var index = 0; index < _pageDigests.length; index++) {
      final encoded = await _rows.get(index);
      if (encoded is! String ||
          sha256.convert(utf8.encode(encoded)) != _pageDigests[index]) {
        throw const FormatException('A staged task snapshot page changed.');
      }
      final page = jsonDecode(encoded) as List<dynamic>;
      for (final row in page) {
        yield row as Map<String, dynamic>;
      }
    }
  }

  Future<void> saveConflictRow(int index, CloudSnapshotTask row) =>
      _rows.put(_maxRows + index, [
        row.task,
        row.entityId,
        row.hasEntityId,
        row.updatedAt,
        row.recordId,
      ]);

  Future<CloudSnapshotTask?> conflictRow(int? index) async {
    if (index == null) return null;
    final row = await _rows.get(_maxRows + index) as List;
    return (
      task: row[0] as Task,
      entityId: row[1] as String,
      hasEntityId: row[2] as bool,
      updatedAt: row[3] as String?,
      recordId: row[4] as String?,
      records: const <(String, Task)>[],
    );
  }

  Future<void> download(
    String owner,
    Future<Map<String, dynamic>> Function(String?) fetchPage,
  ) async {
    _complete = false;
    _pageDigests.clear();
    await _rows.clear();
    String? cursor;
    String? snapshotId;
    int? revision;
    int? expectedTotal;
    List<int>? previousKey;
    final recordIds = <String>{};
    final cursors = <Digest>{};
    var pageIndex = 0;
    var offset = 0;
    var storedBytes = 0;

    while (true) {
      final response = await fetchPage(cursor);
      final id = response['snapshot_id'];
      final version = response['revision'];
      final total = response['total'];
      final rows = response['tasks'];
      final next = response['next_cursor'];
      final complete = response['complete'];
      if (response['user_id'] != owner ||
          id is! String ||
          id.isEmpty ||
          version is! int ||
          version < 0 ||
          (snapshotId != null && (snapshotId != id || revision != version)) ||
          response['page'] != pageIndex ||
          response['offset'] != offset ||
          total is! int ||
          total < 0 ||
          total > _maxRows ||
          (expectedTotal != null && total != expectedTotal) ||
          rows is! List ||
          rows.length > _maxPageRows ||
          offset + rows.length > total ||
          complete is! bool ||
          complete != (offset + rows.length == total) ||
          !response.containsKey('next_cursor') ||
          (complete
              ? next != null
              : rows.isEmpty ||
                  next is! String ||
                  next.isEmpty ||
                  next.length > _maxCursorLength)) {
        throw const FormatException('The task snapshot page is inconsistent.');
      }

      snapshotId = id;
      revision = version;
      expectedTotal = total;
      if (next is String && !cursors.add(sha256.convert(utf8.encode(next)))) {
        throw const FormatException(
            'The task snapshot repeated a continuation cursor.');
      }
      for (final row in rows) {
        if (row is! Map<String, dynamic> || row['user_id'] != owner) {
          throw const FormatException(
              'The task snapshot record has an invalid owner.');
        }
        final key = utf8.encode(ApiClient.requiredTaskId(row));
        final recordId = row['_id'];
        if (recordId is! String ||
            recordId.isEmpty ||
            !recordIds.add(recordId) ||
            (previousKey != null && _compareKeys(previousKey, key) >= 0)) {
          throw const FormatException(
              'The task snapshot records are out of order or duplicated.');
        }
        previousKey = key;
      }

      final encoded = jsonEncode(rows);
      final bytes = utf8.encode(encoded);
      storedBytes += bytes.length;
      if (storedBytes > _maxBytes) {
        throw const FormatException(
            'The task snapshot exceeded the local storage limit.');
      }
      await _rows.put(pageIndex, encoded);
      _pageDigests.add(sha256.convert(bytes));
      offset += rows.length;
      if (complete) {
        _complete = true;
        return;
      }
      pageIndex++;
      cursor = next as String;
    }
  }

  static int _compareKeys(List<int> left, List<int> right) {
    for (var index = 0; index < left.length && index < right.length; index++) {
      final order = left[index] - right[index];
      if (order != 0) return order;
    }
    return left.length - right.length;
  }
}
