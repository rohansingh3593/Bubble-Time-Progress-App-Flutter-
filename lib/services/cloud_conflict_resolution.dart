part of 'hive_service.dart';

enum CloudConflictDecision { keepLocal, keepRemote, merge }

class CloudConflictField {
  const CloudConflictField(
      this.label, this.local, this.remote, this.overlaps, this.locallyChanged);

  final String label;
  final Map<String, dynamic> local;
  final Map<String, dynamic> remote;
  final bool overlaps;
  final bool locallyChanged;
}

class CloudTaskConflict {
  CloudTaskConflict._(this.id, this._row, List pending)
      : local = pending[1] as Task,
        _base = _pendingBase(pending),
        localDeleted = pending[0] == true,
        remote = _row[1] as Task?,
        _revision = _row[2] as String?,
        _recordId = _row[3] as String?;

  final String id;
  final List _row;
  final Task local;
  final Task? _base;
  final Task? remote;
  final bool localDeleted;
  final String? _revision;
  final String? _recordId;

  bool get canKeepLocal =>
      remote != null && _revision != null && _recordId != null;
  bool get canMerge => canKeepLocal && !localDeleted && fields.isNotEmpty;

  List<CloudConflictField> get fields {
    final other = remote;
    final left = _resolutionFields(local);
    final right =
        other == null ? <String, dynamic>{} : _resolutionFields(other);
    final original = _base;
    final base = original == null ? null : _resolutionFields(original);
    final fields = <CloudConflictField>[];
    for (final group in _cloudFieldGroups.entries) {
      final keys = group.value;
      if (other != null &&
          !keys.any((key) => !_sameValue(left[key], right[key]))) {
        continue;
      }
      final locallyChanged =
          base == null || keys.any((key) => !_sameValue(left[key], base[key]));
      fields.add(CloudConflictField(
        group.key,
        {for (final key in keys) key: left[key]},
        {
          if (other != null)
            for (final key in keys) key: right[key]
        },
        localDeleted ||
            base == null ||
            (locallyChanged &&
                keys.any((key) => !_sameValue(right[key], base[key]))),
        locallyChanged,
      ));
    }
    return fields;
  }

  bool isSameVersion(CloudTaskConflict other) =>
      _row.first == other._row.first &&
      _revision == other._revision &&
      _recordId == other._recordId &&
      jsonEncode(remote == null ? null : _resolutionFields(remote!)) ==
          jsonEncode(
              other.remote == null ? null : _resolutionFields(other.remote!));
}

const _cloudFieldGroups = {
  'Title': ['title'],
  'Notes': ['description'],
  'Schedule and duration': [
    'due_date',
    'start_time',
    'end_time',
    'hour_slot',
    'estimated_minutes',
  ],
  'Completion': ['done', 'status'],
  'Category': ['category'],
  'Priority': ['priority'],
  'Delegate': ['delegated_to'],
  'Recurrence': ['repeat_task', 'repeat_frequency', 'recurring_series_id'],
  'Urgent': ['urgent'],
  'Important': ['important'],
  'Color': ['color_value'],
  'Routine tracking': ['routine_enabled'],
  'Checklist': ['steps'],
};

Map<String, dynamic> _resolutionFields(Task task) =>
    ApiClient.taskUpdateFields(task)..putIfAbsent('steps', () => const []);

bool _sameValue(Object? left, Object? right) => left is List || right is List
    ? jsonEncode(left) == jsonEncode(right)
    : left == right;

// Hive's existing task adapter and outbox prefix remain readable by older builds.
const _conflictPrefix = '__cloud_conflict__';
const _resolutionIndex = 5;

Task? _pendingBase(List pending) =>
    pending.length > 2 ? pending[2] as Task? : null;

String _pendingSignature(List pending) => jsonEncode([
      pending[0],
      ApiClient.taskToPayload(pending[1] as Task),
      if (_pendingBase(pending) case final base?) ApiClient.taskToPayload(base),
      if (pending[0] == true)
        for (final index in [3, 4])
          pending.length > index ? pending[index] : null,
    ]);

extension CloudConflictResolution on HiveService {
  bool get canResolveCloudConflicts =>
      _hasCloudSession && _cloudRecovery == null;

  List<CloudTaskConflict> get cloudTaskConflicts {
    final linked = _box.get(HiveService._cloudAccountKey);
    if (linked == null || linked.firstOrNull != apiBaseUrl) return const [];
    return [
      for (final key in _pendingCloudKeys)
        if (_box.get(key) case final pending?)
          if (_recordedCloudConflict(_cloudTaskId(pending[1] as Task), pending)
              case final conflict?)
            conflict,
    ];
  }

  CloudTaskConflict? _recordedCloudConflict(String id, List pending) {
    final row = _box.get('$_conflictPrefix$id');
    if (row == null || row.first != _pendingSignature(pending)) return null;
    return CloudTaskConflict._(id, row, pending);
  }

  Future<void> _recordCloudConflicts(
      ApiClient client, _CloudSnapshotResult snapshot) {
    return _serializeTaskWrites(() async {
      _requireCloudSession(client);
      final legacy = _legacyCloudConflicts;
      final knownTasks = _knownCloudTasks;
      for (final key in _pendingCloudKeys.toList()) {
        final pending = _box.get(key)!;
        final task = pending[1] as Task;
        final id = _cloudTaskId(task);
        if (legacy.contains(id) || snapshot.blocked.contains(id)) {
          continue;
        }
        final known = knownTasks[id];
        if (known != null && known.localId != task.id) continue;
        final remote = await snapshot.taskFor(id);
        _requireCloudSession(client);
        if (remote != null &&
            remote.hasEntityId &&
            remote.entityId != task.id) {
          continue;
        }
        final existing = _recordedCloudConflict(id, pending);
        final delete = pending[0] == true;
        if (remote == null) {
          if (!snapshot.canReconcile ||
              snapshot.present.contains(id) ||
              (known == null && existing == null) ||
              (delete && existing == null)) {
            continue;
          }
        } else if (existing == null &&
            (delete
                ? _matchesDeleteRevision(pending, remote)
                : _cloudChanges(task, _pendingBase(pending), remote.task) !=
                    null)) {
          continue;
        }
        if (existing != null && _matchesReviewedRemote(existing, remote)) {
          continue;
        }
        await _box.put('$_conflictPrefix$id', [
          _pendingSignature(pending),
          remote?.task,
          remote?.updatedAt,
          remote?.recordId,
        ]);
      }
    });
  }

  bool _matchesReviewedRemote(
      CloudTaskConflict review, CloudSnapshotTask? remote) {
    final previous = review.remote;
    if (previous == null || remote == null) {
      return previous == null && remote == null;
    }
    final oldFields = _resolutionFields(previous);
    final newFields = _resolutionFields(remote.task);
    return remote.updatedAt == review._revision &&
        remote.recordId == review._recordId &&
        oldFields.keys
            .every((key) => _sameValue(oldFields[key], newFields[key]));
  }

  Future<void> resolveCloudConflict(
      CloudTaskConflict review, CloudConflictDecision decision,
      {Set<String> localFields = const {}}) async {
    final client = _cloudApiClient;
    final owner = _cloudOwner;
    if (client == null || owner == null || !canResolveCloudConflicts) {
      throw const CloudSyncException('Reconnect cloud sync before resolving.');
    }
    try {
      await _queueCloudOperation(() async {
        _requireCloudSession(client);
        try {
          await _withCloudSnapshot(client, owner, (snapshot) async {
            await _recordCloudConflicts(client, snapshot);
            await _serializeTaskWrites(() => _commitCloudDecision(
                client, snapshot, review, decision, localFields));
          });
        } on ApiException catch (error) {
          if (error.statusCode != 409 && error.statusCode != 404) rethrow;
          await _withCloudSnapshot(client, owner,
              (snapshot) => _recordCloudConflicts(client, snapshot));
          throw const CloudSyncException(
              'The server could not apply this resolution. Review the latest version and try again.');
        }
        _scheduleCloudPull();
      });
    } on CloudSyncException {
      rethrow;
    } catch (error, stackTrace) {
      if (!identical(client, _cloudApiClient)) {
        throw const CloudSyncException('Cloud sync was disconnected.');
      }
      throw await _cloudFailed(client, error, stackTrace);
    }
  }

  Future<void> _commitCloudDecision(
    ApiClient client,
    _CloudSnapshotResult snapshot,
    CloudTaskConflict review,
    CloudConflictDecision decision,
    Set<String> localFields,
  ) async {
    _requireCloudSession(client);
    final key = '${HiveService._pendingCloudPrefix}${review.id}';
    final pending = _box.get(key);
    final remote = await snapshot.taskFor(review.id);
    _requireCloudSession(client);
    final known = _knownCloudTasks[review.id];
    final account = _box.get(HiveService._cloudAccountKey);
    if (!snapshot.canReconcile ||
        !listEquals(account, [apiBaseUrl, _cloudOwner]) ||
        _legacyCloudConflicts.contains(review.id) ||
        (known != null && known.localId != review.local.id) ||
        (remote == null && snapshot.present.contains(review.id)) ||
        (remote != null &&
            remote.hasEntityId &&
            remote.entityId != review.local.id) ||
        pending == null ||
        _recordedCloudConflict(review.id, pending)?._row.first !=
            review._row.first ||
        !_matchesReviewedRemote(review, remote)) {
      throw const CloudSyncException(
          'This conflict changed or could not be verified. Review the latest version before applying.');
    }
    if ((decision == CloudConflictDecision.keepLocal && !review.canKeepLocal) ||
        (decision == CloudConflictDecision.merge &&
            (!review.canMerge ||
                !review.fields
                    .map((field) => field.label)
                    .toSet()
                    .containsAll(localFields)))) {
      throw const CloudSyncException(
          'This choice is unavailable for this conflict.');
    }
    final local = pending[1] as Task;
    Task? accepted = remote?.task.copyWith(magicEstimate: local.magicEstimate);
    var revision = remote?.updatedAt;
    var recordId = remote?.recordId;
    if (decision != CloudConflictDecision.keepRemote && remote != null) {
      if (review.localDeleted) {
        await client.deleteTaskAtRevision(local,
            updatedAt: remote.updatedAt!, recordId: remote.recordId!);
        accepted = null;
      } else {
        final changes = {
          for (final field in review.fields)
            if (decision == CloudConflictDecision.keepLocal ||
                localFields.contains(field.label))
              ...field.local,
        };
        if (changes.isNotEmpty) {
          final response = await client.updateTask(local, changes,
              expectedUpdatedAt: remote.updatedAt,
              expectedRecordId: remote.recordId);
          final saved = (response['task'] as Map).cast<String, dynamic>();
          if (saved['_id'] != recordId || saved['updated_at'] is! String) {
            throw const FormatException(
                'Invalid conflict resolution acknowledgement.');
          }
          accepted = ApiClient.taskFromPayload(saved, existing: local);
          revision = saved['updated_at'] as String;
        }
      }
    }
    _requireCloudSession(client);
    // Record accepted cloud state before changing any local task buckets.
    final committed = [
      ...pending.take(_resolutionIndex),
      for (var i = pending.length; i < _resolutionIndex; i++) null,
      [accepted, revision, recordId, account],
    ];
    _hasAcceptedCloudResolution = true;
    await _box.put(key, committed);
    await _box.flush();
    await _finishCloudResolution(key, committed);
  }

  Future<void> _recoverAcceptedCloudResolutions() async {
    for (final key in _pendingCloudKeys.toList()) {
      final pending = _box.get(key)!;
      if (pending.length > _resolutionIndex) {
        await _finishCloudResolution(key, pending);
      }
    }
    _hasAcceptedCloudResolution = false;
  }

  Future<void> _finishCloudResolution(String key, List committed) async {
    final local = committed[1] as Task;
    final id = _cloudTaskId(local);
    final accepted = committed[_resolutionIndex] as List;
    final account = _box.get(HiveService._cloudAccountKey);
    if (account == null || !listEquals(account, accepted[3] as List?)) {
      throw const CloudSyncException(
          'This saved resolution belongs to another sync account.');
    }
    final chosen = accepted[0] as Task?;
    if (chosen != null &&
        (chosen.id != local.id || _cloudTaskId(chosen) != id)) {
      throw const CloudSyncException(
          'This saved resolution has a task identity mismatch.');
    }
    final known = _knownCloudTasks;
    final records = (_localCloudIndex()[id] ?? []).where(
        (entry) => entry.$2.id == local.id && _cloudTaskId(entry.$2) == id);
    if (chosen == null) {
      final buckets = <String, List<Task>>{
        for (final (date, _) in records)
          date: _box
              .get(date)!
              .cast<Task>()
              .where((task) => task.id != local.id)
              .toList(),
      };
      if (buckets.isNotEmpty) {
        await _writeTaskBuckets(buckets, dedupeRecurring: false);
        for (final date in buckets.keys) {
          await recalculateProductivitySnapshotForDate(DateTime.parse(date));
        }
      }
      known.remove(id);
    } else {
      await _recordTaskMove(
          records.map((record) => record.$1).toSet().toList(), chosen);
      known[id] = (
        localId: chosen.id,
        updatedAt: accepted[1] as String?,
        recordId: accepted[2] as String?,
      );
    }
    await _saveKnownCloudTasks(known);
    await _box.flush();
    await _box.deleteAll([key, '$_conflictPrefix$id']);
    await _box.flush();
  }
}
