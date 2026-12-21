import 'package:flutter/foundation.dart';

import '../models/task_model.dart';
import 'api_client.dart';

typedef CloudSnapshotTask = ({
  Task task,
  String entityId,
  bool hasEntityId,
  String? updatedAt,
  String? recordId,
  List<(String, Task)> records,
});

/// Decodes a pull against the local index and in-flight mutation intents.
/// The caller runs this inside the task write queue before applying any rows.
({
  Set<String> blocked,
  Set<String> present,
  Map<String, CloudSnapshotTask> tasks,
  int unresolved,
}) validateCloudSnapshot(
  Iterable<Object?> records, {
  required Map<String, List<(String, Task)>> index,
  required Set<String> retired,
  required List? Function(String) pendingMutationFor,
}) {
  final blocked = <String>{};
  final present = <String>{};
  final tasks = <String, CloudSnapshotTask>{};
  final keysByLocalId = <String, List<String>>{};
  var unresolved = 0;
  for (final record in records) {
    String? key;
    try {
      if (record is! Map<String, dynamic>) {
        throw const FormatException('Invalid task record.');
      }
      key = ApiClient.requiredTaskId(record);
      if (!present.add(key)) {
        throw const FormatException('Duplicate remote task key.');
      }
      if (retired.contains(key)) continue;
      final entityId = ApiClient.taskEntityId(record);
      final hasEntityId = record['entity_id'] != null;
      final matches =
          _matchingCloudRecords(index, key, entityId, hasEntityId: hasEntityId);
      final existing = matches.firstOrNull?.$2;
      final queued = pendingMutationFor(key) ??
          (existing == null
              ? null
              : pendingMutationFor(ApiClient.taskCloudId(existing)));
      var preserved = existing;
      if (queued != null &&
          (!hasEntityId || (queued[1] as Task).id == entityId)) {
        if (queued[0] == true) {
          // A conflicted delete can restore the remote task and retain
          // local-only fields, such as the estimate, from its intent.
          preserved ??= queued[1] as Task;
        } else if (queued.length > 2) {
          preserved = queued[2] as Task? ?? existing;
        }
      }
      final task = ApiClient.taskFromPayload(record, existing: preserved);
      final revision = record['updated_at'];
      if (revision != null && revision is! String) {
        throw const FormatException('Invalid task revision.');
      }
      final recordId = record['_id'];
      tasks[key] = (
        task: task,
        entityId: entityId,
        hasEntityId: hasEntityId,
        updatedAt: revision is String && revision.isNotEmpty ? revision : null,
        recordId: recordId is String && recordId.isNotEmpty ? recordId : null,
        records: matches
      );
      (keysByLocalId[task.id] ??= []).add(key);
    } on FormatException {
      if (key != null) blocked.add(key);
      unresolved++;
    }
  }

  for (final keys in keysByLocalId.values.where((keys) => keys.length > 1)) {
    final entity = tasks[keys.first]!.entityId;
    if (keys.contains(entity) &&
        !blocked.contains(entity) &&
        keys.every((key) =>
            tasks[key]!.hasEntityId && tasks[key]!.entityId == entity)) {
      // A repaired entity can retain an archival alias on the server.
      retired.addAll(keys.where((key) => key != entity));
    } else {
      blocked.addAll(keys);
      unresolved++;
      debugPrint('Cloud snapshot contains conflicting task identities.');
    }
  }
  tasks.removeWhere((key, _) => blocked.contains(key) || retired.contains(key));
  return (
    blocked: blocked,
    present: present,
    tasks: tasks,
    unresolved: unresolved
  );
}

List<(String, Task)> _matchingCloudRecords(
    Map<String, List<(String, Task)>> index, String key, String entityId,
    {required bool hasEntityId}) {
  final records = {...?index[key], ...?index[entityId]}.toList();
  if (records.map((item) => item.$2.id).toSet().length > 1 ||
      (hasEntityId && records.any((item) => item.$2.id != entityId))) {
    throw const FormatException('A remote task has a conflicting identity.');
  }
  return records;
}
