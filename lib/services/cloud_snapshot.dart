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
  final identities = CloudSnapshotIdentities();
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
      final task = decodeCloudSnapshotTask(record, key,
          index: index, pendingMutationFor: pendingMutationFor);
      tasks[key] = task;
      identities.add(key, task);
    } on FormatException {
      if (key != null) blocked.add(key);
      unresolved++;
    }
  }

  unresolved += identities.finish(blocked, retired);
  tasks.removeWhere((key, _) => blocked.contains(key) || retired.contains(key));
  return (
    blocked: blocked,
    present: present,
    tasks: tasks,
    unresolved: unresolved
  );
}

typedef _Identity = ({String key, String entity, bool explicit});

class CloudSnapshotIdentityConflict extends FormatException {
  const CloudSnapshotIdentityConflict()
      : super('A remote task has a conflicting identity.');
}

/// Keep only identity metadata for alias checks that extend across pages.
class CloudSnapshotIdentities {
  final _first = <String, _Identity>{};
  final _aliases = <String, List<_Identity>>{};

  void add(String key, CloudSnapshotTask task) {
    final id = task.task.id;
    final identity =
        (key: key, entity: task.entityId, explicit: task.hasEntityId);
    final first = _first.putIfAbsent(id, () => identity);
    if (first.key != key) (_aliases[id] ??= [first]).add(identity);
  }

  int finish(Set<String> blocked, Set<String> retired) {
    var unresolved = 0;
    for (final aliases in _aliases.values) {
      final entity = aliases.first.entity;
      if (!blocked.contains(entity) &&
          aliases.any((row) => row.key == entity) &&
          aliases.every((row) => row.explicit && row.entity == entity)) {
        // A repaired entity can retain an archival alias on the server.
        retired.addAll(
            aliases.map((row) => row.key).where((key) => key != entity));
      } else {
        blocked.addAll(aliases.map((row) => row.key));
        unresolved++;
        debugPrint('Cloud snapshot contains conflicting task identities.');
      }
    }
    _first.clear();
    _aliases.clear();
    return unresolved;
  }
}

CloudSnapshotTask decodeCloudSnapshotTask(
  Map<String, dynamic> record,
  String key, {
  required Map<String, List<(String, Task)>> index,
  required List? Function(String) pendingMutationFor,
}) {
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
  if (queued != null && (!hasEntityId || (queued[1] as Task).id == entityId)) {
    if (queued[0] == true) {
      // A restored conflict retains local-only fields from its delete intent.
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
  return (
    task: task,
    entityId: entityId,
    hasEntityId: hasEntityId,
    updatedAt: revision is String && revision.isNotEmpty ? revision : null,
    recordId: recordId is String && recordId.isNotEmpty ? recordId : null,
    records: matches,
  );
}

List<(String, Task)> _matchingCloudRecords(
    Map<String, List<(String, Task)>> index, String key, String entityId,
    {required bool hasEntityId}) {
  final records = {...?index[key], ...?index[entityId]}.toList();
  if (records.map((item) => item.$2.id).toSet().length > 1 ||
      (hasEntityId && records.any((item) => item.$2.id != entityId))) {
    throw const CloudSnapshotIdentityConflict();
  }
  return records;
}
