import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' show ClientException;
import '../models/instruction.dart';
import '../models/journal_entry.dart';
import '../models/journey_entry.dart';
import '../models/motivation_motto.dart';
import '../models/productivity_snapshot.dart';
import '../models/reward_money.dart';
import '../models/task_model.dart';
import '../models/task_step.dart';
import '../utils/entity_id.dart';
import '../models/user_profile.dart';
import '../constants/dashboard_themes.dart';
import '../services/api_client.dart';
import 'hive_migration_backup.dart';
import '../services/sync_service.dart';
import '../utils/task_time_utils.dart';

enum CloudSyncState {
  disconnected,
  connecting,
  synchronizing,
  connected,
  connectedWithIssues,
  failed
}

typedef _CloudTask = ({
  Task task,
  String entityId,
  bool hasEntityId,
  List<(String, Task)> records,
});
typedef _CloudSnapshotResult = ({
  Set<String> blocked,
  Set<String> present,
  bool canReconcile,
  int unresolved,
});

class CloudSyncException implements Exception {
  const CloudSyncException(this.message);

  final String message;
}

class HiveService {
  HiveService._privateConstructor({
    this.boxName = 'tasksBox',
    this.cloudSyncAvailable = _cloudSyncEnabled,
    this.apiBaseUrl = _cloudApiBaseUrl,
    this.webSocketUrl = _cloudWebSocketUrl,
  });

  @visibleForTesting
  HiveService.forTesting({
    required String boxName,
    required String apiBaseUrl,
    required String webSocketUrl,
  }) : this._privateConstructor(
          boxName: boxName,
          cloudSyncAvailable: true,
          apiBaseUrl: apiBaseUrl,
          webSocketUrl: webSocketUrl,
        );

  static final HiveService instance = HiveService._privateConstructor();

  final String boxName;
  final bool cloudSyncAvailable;
  final String apiBaseUrl;
  final String webSocketUrl;

  static const _categoriesKey = '__meta_categories__';
  static const _delegatesKey = '__meta_delegates__';
  static const _usernameKey = '__meta_username__';
  static const _userProfileKey = '__meta_user_profile__';
  static const _journalPrefix = '__journal__';
  static const _dailyJournalTaskName = 'Daily Journal';
  static const _dailyJournalCategory = 'Journal';
  static const _dailyJournalDescription =
      'Built-in System Task • Completed by saving a journal entry\n'
      '⏰ Schedule Start: 22:00\n'
      '⏰ Schedule End: 00:00\n'
      '⏰ Schedule Bonus: 20 points';
  static const _legacyScheduledTimeMarker = '⏰ Scheduled:';
  static const _scheduleStartMarker = '⏰ Schedule Start:';
  static const _scheduleEndMarker = '⏰ Schedule End:';
  static const _scheduleBonusMarker = '⏰ Schedule Bonus:';
  static const _defaultScheduleBonusPoints = 20;
  static const _journeyPrefix = '__journey__';
  static const _productivityPrefix = '__productivity_snapshot__';
  static const _instructionPrefix = '__instruction__';
  static const _rewardLedgerPrefix = '__reward_ledger__';
  static const _rewardGoalPrefix = '__reward_goal__';
  static const _mottoListKey = '__motivation_mottos__';
  static const _mottoSettingsKey = '__motivation_motto_settings__';
  static const _autoJourneyPrefix = 'auto_journey_';
  static const _schemaVersionKey = '__meta_schema_version__';
  static const _pendingTaskMoveKey = '__pending_task_move__';
  static const _dashboardThemeKey = '__meta_dashboard_theme__';
  static const _dashboardPaletteKey = '__meta_dashboard_palette__';
  static const _appFontFamilyKey = '__meta_app_font_family__';
  static const _appFontScaleKey = '__meta_app_font_scale__';
  static const _appFontWeightKey = '__meta_app_font_weight__';
  static const _dashboardLayoutStyleKey = '__meta_dashboard_layout_style__';
  static const _dashboardCardAnimationKey = '__meta_dashboard_card_animation__';
  static const _dashboardAnimationSpeedKey =
      '__meta_dashboard_animation_speed__';
  static const _dashboardChartStyleKey = '__meta_dashboard_chart_style__';
  static const _dashboardIconPackKey = '__meta_dashboard_icon_pack__';
  static const _followSystemThemeKey = '__meta_follow_system_theme__';
  static const _autoDayNightKey = '__meta_auto_day_night__';
  static const _adaptiveColorsKey = '__meta_adaptive_colors__';
  static const int _currentSchemaVersion = 4;
  static const _legacyCloudConflictsKey = '__meta_legacy_cloud_conflicts__';
  static const bool _cloudSyncEnabled = bool.fromEnvironment(
    'MOMENTUM_CLOUD_SYNC_ENABLED',
    defaultValue: false,
  );
  static const String _cloudApiBaseUrl = String.fromEnvironment(
    'MOMENTUM_API_BASE_URL',
    defaultValue: 'https://api.momentum.com',
  );
  static const String _cloudWebSocketUrl = String.fromEnvironment(
    'MOMENTUM_WS_URL',
    defaultValue: 'wss://api.momentum.com/ws',
  );
  static const _cloudAccountKey = '__meta_cloud_account__';
  static const _knownCloudTasksKey = '__meta_known_cloud_tasks__';
  static final _occurrenceIdSuffix = RegExp(r':occ:\d{4}-\d{2}-\d{2}$');

  static const List<String> _defaultCategories = [
    'Work',
    'Personal',
    'Study',
    'Health',
    'Finance',
    _dailyJournalCategory,
  ];
  late Box<List> _box;
  final _cloudState = ValueNotifier(CloudSyncState.disconnected);
  ValueListenable<CloudSyncState> get cloudSyncState => _cloudState;
  String? cloudSyncError;
  int cloudSyncIssueCount = 0;

  bool get _hasCloudSession =>
      _cloudState.value == CloudSyncState.connected ||
      _cloudState.value == CloudSyncState.connectedWithIssues;

  ApiClient? _cloudApiClient;
  SyncService? _cloudSyncService;
  bool _connectingCloud = false;
  bool _refreshRequested = false;
  Timer? _cloudPullDebounce;
  String? _cloudOwner;
  Future<void> _cloudQueue = Future<void>.value();
  Future<void> _cloudShutdown = Future<void>.value();
  Future<void> _taskWriteQueue = Future<void>.value();

  Future<void> init() async {
    if (!Hive.isAdapterRegistered(1)) {
      Hive.registerAdapter(TaskStepAdapter());
    }
    if (!Hive.isAdapterRegistered(0)) {
      Hive.registerAdapter(TaskAdapter());
    }

    _box = await Hive.openBox<List>(boxName, crashRecovery: false);
    await _runMigrationsIfNeeded();
    await _recoverPendingTaskMove();
    await refreshProductivitySnapshotsFromTasks();
  }

  static const _pendingCloudPrefix = '__cloud_pending__';

  Future<void> connectCloudSync(String token) async {
    if (!cloudSyncAvailable || _connectingCloud) {
      throw const CloudSyncException(
          'A synchronization attempt is already in progress or unavailable.');
    }
    if (!kDebugMode &&
        (Uri.parse(apiBaseUrl).scheme != 'https' ||
            Uri.parse(webSocketUrl).scheme != 'wss')) {
      throw const CloudSyncException('Cloud sync requires HTTPS and WSS.');
    }

    _connectingCloud = true;
    _closeCloudSession();
    _cloudState.value = CloudSyncState.connecting;
    cloudSyncError = null;
    cloudSyncIssueCount = 0;
    final apiClient = ApiClient(baseUrl: apiBaseUrl, accessToken: token);
    final sync = SyncService(websocketUrl: webSocketUrl, apiClient: apiClient);
    try {
      await _cloudShutdown;
      _cloudApiClient = apiClient;
      _cloudSyncService = sync;
      final owner = await _retryCloudRequest(apiClient.fetchOwner);
      final account = [apiBaseUrl, owner];
      final existing = _box.get(_cloudAccountKey);
      if (existing != null && !listEquals(existing, account)) {
        throw const CloudSyncException(
            'This local database is linked to another sync account.');
      }

      _cloudState.value = CloudSyncState.synchronizing;
      await sync.connect(
        onEvent: _handleCloudEvent,
        onDisconnected: () {
          if (identical(sync, _cloudSyncService) && !_connectingCloud) {
            _cloudFailed(const CloudSyncException(
                'Cloud sync was disconnected. Reconnect to retry.'));
          }
        },
      );
      _cloudOwner = owner;
      await _queueCloudOperation(() => _synchronizeCloud(apiClient, owner));
      if (!sync.isConnected || !identical(sync, _cloudSyncService)) {
        throw const CloudSyncException(
            'The live connection closed during sync. Reconnect to retry.');
      }
      _reportCloudOutcome();
      if (_refreshRequested) _scheduleCloudPull();
    } catch (error) {
      final failure = _cloudFailed(error);
      throw failure;
    } finally {
      _connectingCloud = false;
    }
  }

  Future<void> disconnectCloudSync() async {
    _closeCloudSession();
    cloudSyncError = null;
    _cloudState.value = CloudSyncState.disconnected;
    await _cloudShutdown;
    await _cloudQueue;
  }

  void _closeCloudSession() {
    _cloudPullDebounce?.cancel();
    _cloudOwner = null;
    _refreshRequested = false;
    final sync = _cloudSyncService;
    _cloudSyncService = null;
    _cloudApiClient = null;
    if (sync != null) _cloudShutdown = sync.dispose();
  }

  CloudSyncException _cloudFailed(Object error) {
    final message = switch (error) {
      CloudSyncException(:final message) => message,
      ApiException(statusCode: 401 || 403) =>
        'The server rejected the token. Check it and reconnect.',
      ApiException(statusCode: 409) =>
        'A remote task has a conflicting identity. Review the records before retrying.',
      FormatException() =>
        'The server returned incomplete task data. Local tasks are still available.',
      _ =>
        'Cloud sync could not finish. Check the server and reconnect to retry.',
    };
    _closeCloudSession();
    cloudSyncError = message;
    _cloudState.value = CloudSyncState.failed;
    return CloudSyncException(message);
  }

  Future<T> _retryCloudRequest<T>(Future<T> Function() request) async {
    const delays = [
      Duration(milliseconds: 200),
      Duration(milliseconds: 500),
    ];
    for (var attempt = 0;; attempt++) {
      try {
        return await request().timeout(const Duration(seconds: 8));
      } catch (error) {
        final retryable = error is TimeoutException ||
            error is ClientException ||
            (error is ApiException &&
                (error.statusCode == 408 ||
                    error.statusCode == 429 ||
                    error.statusCode >= 500));
        if (!retryable || attempt == delays.length) rethrow;
        await Future<void>.delayed(delays[attempt]);
      }
    }
  }

  Future<void> _queueCloudOperation(Future<void> Function() action) {
    final operation = _cloudQueue.then((_) => action());
    _cloudQueue = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> pullCloudTasks() async {
    final apiClient = _cloudApiClient;
    final owner = _cloudOwner;
    if (apiClient == null || owner == null || !_hasCloudSession) return;
    try {
      await _queueCloudOperation(() async {
        if (!identical(apiClient, _cloudApiClient)) return;
        _refreshRequested = false;
        await _synchronizeCloud(apiClient, owner);
        if (identical(apiClient, _cloudApiClient)) _reportCloudOutcome();
      });
    } catch (error) {
      if (identical(apiClient, _cloudApiClient)) _cloudFailed(error);
    }
  }

  Future<void> _synchronizeCloud(ApiClient client, String owner) async {
    Future<_CloudSnapshotResult> refresh() async {
      final snapshot =
          await _retryCloudRequest(() => client.fetchTaskSnapshot(owner));
      return _applyCloudSnapshot(client, owner, snapshot.records,
          authoritative: snapshot.authoritative);
    }

    var snapshot = await refresh();
    final writes = await _sendPendingCloudWrites(client, snapshot);
    if (writes.sent) snapshot = await refresh();
    cloudSyncIssueCount = snapshot.unresolved + writes.unresolved;
  }

  void _reportCloudOutcome() {
    _cloudState.value = cloudSyncIssueCount == 0
        ? CloudSyncState.connected
        : CloudSyncState.connectedWithIssues;
  }

  void _handleCloudEvent(String event, Map<String, dynamic> data) {
    // Deletion notifications can arrive late or be missed entirely. Only
    // the authenticated complete snapshot can confirm a known task is gone.
    if (const {
      'task_created',
      'task_updated',
      'task_completed',
      'schedule_changed',
      'task_deleted',
    }.contains(event)) {
      _refreshRequested = true;
      if (!_connectingCloud) _scheduleCloudPull();
    }
  }

  void _scheduleCloudPull() {
    _cloudPullDebounce?.cancel();
    _cloudPullDebounce = Timer(const Duration(milliseconds: 220), () {
      unawaited(pullCloudTasks());
    });
  }

  Map<String, List<(String, Task)>> _localCloudIndex() {
    final index = <String, List<(String, Task)>>{};
    for (final key in _taskDateKeys) {
      for (final task in _box.get(key)!.cast<Task>()) {
        if (_isDailyJournalTask(task)) continue;
        for (final id in {_cloudTaskId(task), task.id}) {
          (index[id] ??= []).add((key, task));
        }
      }
    }
    return index;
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

  Map<String, String> get _knownCloudTasks => {
        for (final entry in (_box.get(_knownCloudTasksKey) ?? []))
          entry[0] as String: entry[1] as String,
      };

  Future<void> _saveKnownCloudTasks(Map<String, String> known) => _box.put(
      _knownCloudTasksKey,
      known.entries.map((entry) => [entry.key, entry.value]).toList());

  Future<_CloudSnapshotResult> _applyCloudSnapshot(
      ApiClient client, String owner, List<dynamic> records,
      {required bool authoritative}) async {
    return _serializeTaskWrites(() async {
      if (!identical(client, _cloudApiClient) || owner != _cloudOwner) {
        throw const CloudSyncException(
            'Cloud sync was interrupted. Reconnect to retry.');
      }
      final account = [apiBaseUrl, owner];
      final linked = _box.get(_cloudAccountKey);
      if (linked != null && !listEquals(linked, account)) {
        throw const CloudSyncException(
            'The snapshot belongs to a different account.');
      }

      final index = _localCloudIndex();
      final retired = _legacyCloudConflicts;
      final blocked = <String>{};
      final present = <String>{};
      final tasks = <String, _CloudTask>{};
      final keysByLocalId = <String, List<String>>{};
      var unresolved = 0;
      for (final (position, record) in records.indexed) {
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
          final matches = _matchingCloudRecords(index, key, entityId,
              hasEntityId: hasEntityId);
          final task = ApiClient.taskFromPayload(record,
              existing: matches.firstOrNull?.$2);
          tasks[key] = (
            task: task,
            entityId: entityId,
            hasEntityId: hasEntityId,
            records: matches
          );
          (keysByLocalId[task.id] ??= []).add(key);
        } on FormatException catch (error) {
          debugPrint('Cloud task row ${position + 1}: ${error.message}');
          if (key != null) blocked.add(key);
          unresolved++;
        }
      }

      for (final keys
          in keysByLocalId.values.where((keys) => keys.length > 1)) {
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
      tasks.removeWhere(
          (key, _) => blocked.contains(key) || retired.contains(key));
      if (tasks.isEmpty && unresolved > 0) {
        throw const CloudSyncException(
            'The server returned no usable task records. Review the remote records before retrying.');
      }

      if (linked == null) await _box.put(_cloudAccountKey, account);
      final known = _knownCloudTasks;
      final canReconcile = authoritative && unresolved == 0;
      for (final entry in tasks.entries) {
        final matches = entry.value.records;
        final updated = _withNormalizedTaskName(entry.value.task);
        final original = matches.firstOrNull?.$2;
        final localKey = original == null ? entry.key : _cloudTaskId(original);
        if (_box.containsKey('$_pendingCloudPrefix$localKey') ||
            _box.containsKey('$_pendingCloudPrefix${entry.key}')) {
          // A validated row for the same entity means a queued edit must
          // update it, even if the first upload raced the snapshot.
          if (localKey == entry.key) known[entry.key] = updated.id;
          continue;
        }
        final target = _formatKey(updated.dueDate);
        if (matches.length != 1 ||
            matches.single.$1 != target ||
            !mapEquals(
              ApiClient.taskToPayload(original!)..remove('steps'),
              ApiClient.taskToPayload(updated)..remove('steps'),
            ) ||
            !_sameCloudSteps(original, updated)) {
          await _recordTaskMove(
              matches.map((item) => item.$1).toSet().toList(), updated);
        }
        known[entry.key] = updated.id;
      }
      if (canReconcile) {
        for (final id
            in known.keys.toSet().difference(present).difference(retired)) {
          if (_box.containsKey('$_pendingCloudPrefix$id')) continue;
          for (final key in _taskDateKeys.toList()) {
            final previous = _box.get(key)!.cast<Task>();
            final remaining = previous
                .where((task) =>
                    task.id != known[id] ||
                    _cloudTaskId(task) != id ||
                    _isDailyJournalTask(task))
                .toList();
            if (remaining.length == previous.length) continue;
            await _box.put(key, remaining);
            await recalculateProductivitySnapshotForDate(DateTime.parse(key));
          }
          known.remove(id);
        }
      }
      await _saveKnownCloudTasks(known);
      if (retired.isNotEmpty) {
        await _box.put(_legacyCloudConflictsKey, retired.toList());
      }
      return (
        blocked: blocked,
        present: present,
        canReconcile: canReconcile,
        unresolved: unresolved
      );
    });
  }

  bool _sameCloudSteps(Task left, Task right) {
    final a = left.steps;
    final b = right.steps;
    if (a == null || b == null) return a == b;
    return a.length == b.length &&
        a.indexed
            .every((entry) => mapEquals(entry.$2.toMap(), b[entry.$1].toMap()));
  }

  Iterable<String> get _pendingCloudKeys => _box.keys
      .whereType<String>()
      .where((key) => key.startsWith(_pendingCloudPrefix));

  Future<({bool sent, int unresolved})> _sendPendingCloudWrites(
      ApiClient client, _CloudSnapshotResult snapshot) async {
    var sent = false;
    var unresolved = 0;
    for (final key in _pendingCloudKeys.toList()) {
      if (!identical(client, _cloudApiClient)) break;
      final pending = _box.get(key);
      if (pending == null) continue;
      final task = pending[1] as Task;
      final id = _cloudTaskId(task);
      final delete = pending[0] == true;
      final knownId = _knownCloudTasks[id];
      final known = knownId == task.id;
      if (_legacyCloudConflicts.contains(id) ||
          snapshot.blocked.contains(id) ||
          (knownId != null && !known) ||
          (!delete &&
              known &&
              snapshot.canReconcile &&
              !snapshot.present.contains(id))) {
        // Keep the pending local record for review. An edit is never used
        // to recreate a task the authoritative server says is gone.
        unresolved++;
        continue;
      }

      try {
        if (delete) {
          await _retryCloudRequest(() => client.deleteTask(task));
        } else if (known || snapshot.present.contains(id)) {
          // A deletion can race the snapshot. PUT fails if the task is gone;
          // POST would recreate it and undo the remote deletion.
          await _retryCloudRequest(() => client.updateTask(task));
        } else {
          await _retryCloudRequest(() => client.createTask(task));
        }
      } on ApiException catch (error) {
        if (error.statusCode == 409 || (!delete && error.statusCode == 404)) {
          unresolved++;
          continue;
        }
        if (!delete || error.statusCode != 404) rethrow;
        // An earlier delete can have committed before its response was lost.
      }
      sent = true;
      await _serializeTaskWrites(() async {
        final known = _knownCloudTasks;
        if (delete) {
          known.remove(id);
        } else {
          known[id] = task.id;
        }
        await _saveKnownCloudTasks(known);
        if (identical(_box.get(key), pending)) await _box.delete(key);
      });
    }
    return (sent: sent, unresolved: unresolved);
  }

  Future<void> _syncCloudUpsert(Task task) => _queueCloudWrite(task, false);
  Future<void> _syncCloudDelete(Task task) => _queueCloudWrite(task, true);

  Future<void> _queueCloudWrite(Task task, bool delete) async {
    if (!cloudSyncAvailable ||
        !_box.containsKey(_cloudAccountKey) ||
        _isDailyJournalTask(task)) {
      return;
    }
    await _box.put('$_pendingCloudPrefix${_cloudTaskId(task)}', [delete, task]);
    if (_hasCloudSession) _scheduleCloudPull();
  }

  String _cloudTaskId(Task task) => ApiClient.taskCloudId(task);

  Task _withNormalizedTaskName(Task task) {
    return task.copyWith(task: task.task.trim(), steps: taskSteps(task));
  }

  List<Task> _dedupeRecurringTasksForDate(List<Task> tasks) {
    final result = <Task>[];
    final recurringIndex = <String, int>{};

    for (final task in tasks) {
      if (!task.repeatTask || task.id.startsWith('recovery:')) {
        result.add(task);
        continue;
      }

      final recurringKey = _recurringIdentityKey(task);
      if (!recurringIndex.containsKey(recurringKey)) {
        recurringIndex[recurringKey] = result.length;
        result.add(task);
        continue;
      }

      final existingPos = recurringIndex[recurringKey]!;
      final existing = result[existingPos];
      final existingTerminal =
          _isTerminalStatus(existing.status) || existing.done;
      final incomingTerminal = _isTerminalStatus(task.status) || task.done;

      // Prefer finalized occurrence records over not-started duplicates.
      if (!existingTerminal && incomingTerminal) {
        result[existingPos] = task;
      }
    }

    return result;
  }

  String _recurringIdentityKey(Task task) {
    final due =
        DateTime(task.dueDate.year, task.dueDate.month, task.dueDate.day);
    return '${task.task.trim().toLowerCase()}|${task.category.trim().toLowerCase()}|${_normalizedRepeatFrequency(task.repeatFrequency)}|${_formatKey(due)}';
  }

  Future<void> _runMigrationsIfNeeded() async {
    final storedVersion = _readStoredSchemaVersion();
    if (storedVersion > _currentSchemaVersion || storedVersion < 0) {
      throw const HiveMigrationException(
          'This database requires a different Momentum version.');
    }
    if (storedVersion == _currentSchemaVersion) return;

    await backupBeforeMigration(_box, storedVersion);
    await _recoverPendingTaskMove();
    if (storedVersion < 1) {
      await _migrateToV1();
    }

    await _migrateTaskIdentityAndSteps(generateLegacyAlias: storedVersion < 3);
    // Hive readers decode the append-only history as well as current rows.
    // Remove superseded type-1 frames after the live records and backup are safe.
    await _box.compact();
    await _box.put(_schemaVersionKey, <int>[_currentSchemaVersion]);
    await _box.flush();
  }

  /// Writes every legacy date list before the version marker. A retry preserves
  /// IDs already written, and the original descriptions are never discarded.
  Future<void> _migrateTaskIdentityAndSteps(
      {required bool generateLegacyAlias}) async {
    final dateKeys = _taskDateKeys.toList();
    final reserved = <String, Set<String>>{};
    final originalIds = <String>{};
    String? aliasFor(Task task) =>
        task.legacyCloudId ??
        (generateLegacyAlias ? ApiClient.legacyTaskCloudId(task) : null);
    for (final key in dateKeys) {
      for (final task in _box.get(key)!.cast<Task>()) {
        originalIds.add(task.id);
        (reserved[aliasFor(task) ?? task.id] ??= {}).add(task.id);
      }
    }
    final conflicts = _legacyCloudConflicts;
    conflicts.addAll(reserved.entries
        .where((entry) => entry.value.length > 1)
        .map((e) => e.key));
    if (conflicts.isNotEmpty) {
      await _box.put(_legacyCloudConflictsKey, conflicts.toList());
      await _box.flush();
    }
    final taskIds = <String>{};
    final stepIds = <String>{};
    final remoteIds = <String>{};
    for (final key in dateKeys) {
      final records = _box.get(key)!.cast<Task>();
      final migrated = <Task>[];
      for (final task in records) {
        var id = task.id;
        if (!taskIds.add(id)) {
          do {
            id = newEntityId();
          } while (originalIds.contains(id) || !taskIds.add(id));
        }
        var alias = aliasFor(task);
        if (conflicts.contains(alias) || id != task.id) alias = null;
        if (conflicts.contains(alias ?? id) ||
            remoteIds.contains(alias ?? id) ||
            (alias == null &&
                (reserved[id]?.any((owner) => owner != task.id) ?? false))) {
          var separateKey = 'resolved:$id';
          while (reserved.containsKey(separateKey) ||
              conflicts.contains(separateKey) ||
              remoteIds.contains(separateKey)) {
            separateKey = 'resolved:$separateKey';
          }
          alias = separateKey;
        }
        // Keep a repaired mapping explicit while a pre-v3 migration can retry.
        if (generateLegacyAlias && alias == null) alias = id;
        remoteIds.add(alias ?? id);
        final steps = <TaskStep>[];
        for (final step in taskSteps(task)) {
          var stepId = step.id;
          while (!stepIds.add(stepId)) {
            stepId = newEntityId();
          }
          steps.add(step.copyWith(id: stepId));
        }
        migrated.add(task.copyWith(
          id: id,
          steps: steps,
          legacyCloudId: alias,
          clearLegacyCloudId: alias == null,
        ));
      }
      await _box.put(key, migrated);
    }
    await _box.flush();
  }

  Iterable<String> get _taskDateKeys => _box.keys
      .whereType<String>()
      .where((key) => DateTime.tryParse(key) != null);

  Set<String> get _legacyCloudConflicts =>
      (_box.get(_legacyCloudConflictsKey) ?? []).cast<String>().toSet();

  int get legacyCloudConflictCount => _legacyCloudConflicts.length;

  int _readStoredSchemaVersion() {
    final raw = _box.get(_schemaVersionKey);
    if (raw == null) return 0;

    if (raw.isNotEmpty) {
      final value = raw.first;
      if (value is int) return value;
      if (value is String) {
        final version = int.tryParse(value);
        if (version != null) return version;
      }
    }

    throw const HiveMigrationException(
        'The database version could not be read.');
  }

  Future<void> _migrateToV1() async {
    final categories = (_box.get(_categoriesKey) ?? <String>[]).cast<String>();
    final delegates = (_box.get(_delegatesKey) ?? <String>[]).cast<String>();

    await _box.put(_categoriesKey, categories.toList());
    await _box.put(_delegatesKey, delegates.toList());
  }

  String _formatKey(DateTime date) {
    return date.toIso8601String().split('T').first;
  }

  List<Task> _storedTasksForDate(DateTime date) {
    final key = _formatKey(date);
    final rawList = _box.get(key);
    if (rawList == null) return <Task>[];
    return rawList
        .cast<Task>()
        .where((task) => !_isDailyJournalTask(task))
        .toList();
  }

  List<Task> getTasksForDate(DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    return [
      ..._storedTasksForDate(day),
      _dailyJournalTaskForDate(day),
    ];
  }

  /// Returns the Master Tasks occurrences applicable to [date]. Existing
  /// occurrence records win over recurring templates, so completion state and
  /// completion timestamps remain the same records used by every dashboard.
  List<Task> getMasterTaskOccurrencesForDate(
    DateTime date, {
    bool includeDisabled = false,
  }) {
    final day = DateTime(date.year, date.month, date.day);
    final allTasks = getAllTasksByDate();
    final exact = allTasks[day] ?? const <Task>[];
    final result = <Task>[];
    final recurringKeys = <String>{};
    final nonRoutineKeys = <String>{};
    final seriesStarts = <String, DateTime>{};
    for (final entry in allTasks.entries) {
      for (final task in entry.value.where((task) => task.repeatTask)) {
        final seriesKey = _recurringSeriesKey(task);
        final taskDay = DateTime(
          task.dueDate.year,
          task.dueDate.month,
          task.dueDate.day,
        );
        final current = seriesStarts[seriesKey];
        if (current == null || taskDay.isBefore(current)) {
          seriesStarts[seriesKey] = taskDay;
        }
      }
    }

    for (final task in exact) {
      if (_isDailyJournalTask(task)) continue;
      if (!includeDisabled && task.repeatTask && !task.routineEnabled) continue;
      result.add(task);
      if (task.repeatTask) recurringKeys.add(_recurringSeriesKey(task));
      if (!task.repeatTask) nonRoutineKeys.add(_nonRoutineTaskKey(task));
    }

    // An unfinished non-routine task remains actionable after its due date.
    // It is still the original Master Task object, not a generated copy.
    for (final entry in allTasks.entries) {
      for (final task in entry.value) {
        if (task.repeatTask || _isDailyJournalTask(task)) continue;
        final status = task.status.trim().toLowerCase();
        if (_isCompletedTask(task) || status == 'cancelled') continue;
        final due = DateTime(
          task.dueDate.year,
          task.dueDate.month,
          task.dueDate.day,
        );
        if (!due.isBefore(day)) continue;
        final taskKey = _nonRoutineTaskKey(task);
        if (nonRoutineKeys.add(taskKey)) result.add(task);
      }
    }

    for (final entry in allTasks.entries) {
      for (final template in entry.value) {
        if (!template.repeatTask || _isDailyJournalTask(template)) continue;
        if (!includeDisabled && !template.routineEnabled) continue;
        final seriesKey = _recurringSeriesKey(template);
        if (recurringKeys.contains(seriesKey)) continue;
        final start = seriesStarts[seriesKey] ??
            DateTime(
              template.dueDate.year,
              template.dueDate.month,
              template.dueDate.day,
            );
        if (!_recurrenceAppliesOn(template, start, day)) continue;
        // This is a read-only occurrence projection of the Master Task. It is
        // not persisted until the user completes it, and therefore cannot
        // create a disconnected or duplicate task collection.
        result.add(template.copyWith(
          id: '${template.id}:occ:${_formatKey(day)}',
          newOccurrence: true,
          dueDate: day,
          done: false,
          status: 'Not Started',
        ));
        recurringKeys.add(seriesKey);
      }
    }

    result.sort((a, b) {
      final aSlot = a.hourSlot ?? 24;
      final bSlot = b.hourSlot ?? 24;
      final byTime = aSlot.compareTo(bSlot);
      return byTime != 0 ? byTime : a.task.compareTo(b.task);
    });
    return result;
  }

  String _recurringSeriesKey(Task task) =>
      '${task.task.trim().toLowerCase()}|${task.category.trim().toLowerCase()}|${_normalizedRepeatFrequency(task.repeatFrequency)}';

  String _nonRoutineTaskKey(Task task) => task.id;

  bool _recurrenceAppliesOn(Task task, DateTime start, DateTime day) {
    if (day.isBefore(start)) return false;
    switch (_normalizedRepeatFrequency(task.repeatFrequency)) {
      case 'daily':
        return true;
      case 'weekly':
        return day.difference(start).inDays % 7 == 0;
      case 'monthly':
        return day.day == start.day;
      case 'yearly':
        return day.month == start.month && day.day == start.day;
      default:
        return _isSameDate(start, day);
    }
  }

  /// Completes or reopens one selected occurrence without mutating a separate
  /// Log & Earn model. The saved record is the same Hive task occurrence read
  /// by Master Tasks, Schedule, Streak, Productivity, and Reports.
  Future<void> setTaskOccurrenceCompleted(
    Task source,
    DateTime occurrenceDate,
    bool completed,
  ) =>
      _serializeTaskWrites(
          () => _setTaskOccurrenceCompleted(source, occurrenceDate, completed));

  Future<void> _setTaskOccurrenceCompleted(
    Task source,
    DateTime occurrenceDate,
    bool completed,
  ) async {
    final day = DateTime(
      occurrenceDate.year,
      occurrenceDate.month,
      occurrenceDate.day,
    );
    final sourceDay = DateTime(
      source.dueDate.year,
      source.dueDate.month,
      source.dueDate.day,
    );
    final key = _formatKey(day);
    final tasks = _storedTasksForDate(day);
    final index = source.repeatTask
        ? tasks
            .indexWhere((task) => _isSameRecurringSeriesIdentity(task, source))
        : tasks.indexWhere((task) => _matchesTaskIdentity(task, source));
    final now = DateTime.now();
    final dueDate = completed
        ? DateTime(
            day.year, day.month, day.day, now.hour, now.minute, now.second)
        : day;
    final occurrence = source.repeatTask
        ? (index >= 0
            ? _withOccurrenceIdentity(source, tasks[index])
            : source.copyWith(
                newOccurrence: true,
                id: _isSameDate(sourceDay, day)
                    ? source.id
                    : '${source.id}:occ:${_formatKey(day)}',
              ))
        : source;
    final updated = _withNormalizedTaskName(occurrence.copyWith(
      done: completed,
      status: completed ? 'Completed' : 'In Progress',
      dueDate: dueDate,
    ));
    if (!source.repeatTask && !_isSameDate(sourceDay, day)) {
      if (!await _updateTaskByReference(source, updated)) {
        throw StateError('Task no longer exists');
      }
      return;
    }
    if (index >= 0) {
      tasks[index] = updated;
    } else {
      tasks.add(updated);
    }
    await _putTasksForKey(key, tasks);
    await recalculateProductivitySnapshotForDate(day);
    if (completed) await _handleRecurringIfNeeded(updated: updated);
    await _syncCloudUpsert(updated);
  }

  Task _dailyJournalTaskForDate(DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    final today = DateTime.now();
    final todayOnly = DateTime(today.year, today.month, today.day);
    final journal = getJournalEntryForDate(day);
    final completed = journal?.hasReflection ?? false;
    final missed = !completed && day.isBefore(todayOnly);
    final journalWordCount =
        journal == null ? 0 : _journalWordCount(journal.reflection);

    return Task(
      id: 'journal:${_formatKey(day)}',
      task: _dailyJournalTaskName,
      done: completed,
      description: completed
          ? 'Built-in System Task • Journal saved successfully\n'
              '📝 Reflection Words: $journalWordCount\n'
              '⏰ Schedule Start: 22:00\n'
              '⏰ Schedule End: 00:00\n'
              '⏰ Schedule Bonus: 20 points'
          : _dailyJournalDescription,
      dueDate: completed ? journal!.date : day,
      priority: 'Important',
      status: completed
          ? 'Completed'
          : missed
              ? 'Missed'
              : 'Not Completed',
      category: _dailyJournalCategory,
      repeatTask: true,
      repeatFrequency: 'Daily',
      urgent: false,
      important: true,
      estimatedMinutes:
          completed ? _journalEstimatedMinutes(journal!.reflection) : 15,
      colorValue: 0xFF7E57C2,
      routineEnabled: true,
    );
  }

  bool _isDailyJournalTask(Task task) {
    return task.task.trim().toLowerCase() ==
            _dailyJournalTaskName.toLowerCase() &&
        task.category.trim().toLowerCase() ==
            _dailyJournalCategory.toLowerCase();
  }

  int _journalWordCount(String reflection) {
    return RegExp(r"\b[\w']+\b").allMatches(reflection).length;
  }

  int _journalEstimatedMinutes(String reflection) {
    final wordCount = _journalWordCount(reflection);
    if (wordCount <= 0) return 0;
    return (wordCount / 10).ceil().clamp(15, 120).toInt();
  }

  bool isDailyJournalTask(Task task) => _isDailyJournalTask(task);

  Future<void> _putTasksForKey(
    String key,
    List<Task> tasks, {
    bool dedupeRecurring = true,
  }) =>
      _writeTaskBuckets({key: tasks}, dedupeRecurring: dedupeRecurring);

  Future<void> _writeTaskBuckets(
    Map<String, List<Task>> buckets, {
    bool dedupeRecurring = true,
    Set<String> queuedIds = const {},
  }) async {
    final writes = <String, List>{};
    final queue = queuedIds.isNotEmpty &&
        cloudSyncAvailable &&
        _box.containsKey(_cloudAccountKey);
    for (final entry in buckets.entries) {
      final filtered =
          entry.value.where((task) => !_isDailyJournalTask(task)).toList();
      final stored =
          dedupeRecurring ? _dedupeRecurringTasksForDate(filtered) : filtered;
      writes[entry.key] = stored;
      if (queue) {
        for (final task
            in stored.where((task) => queuedIds.contains(task.id))) {
          writes['$_pendingCloudPrefix${_cloudTaskId(task)}'] = [false, task];
        }
      }
    }
    // An occurrence and its sync work are saved in the same Hive write.
    await _box.putAll(writes);
    if (queue && _hasCloudSession) _scheduleCloudPull();
  }

  List<String> getCategories() {
    final saved = (_box.get(_categoriesKey) ?? <String>[]).cast<String>();
    final merged = <String>[..._defaultCategories];
    for (final category in saved) {
      if (!merged.any((item) => item.toLowerCase() == category.toLowerCase())) {
        merged.add(category);
      }
    }
    return merged;
  }

  Future<void> addCategory(String category) async {
    final trimmed = category.trim();
    if (trimmed.isEmpty) return;

    final saved =
        (_box.get(_categoriesKey) ?? <String>[]).cast<String>().toList();
    if (!saved.any((item) => item.toLowerCase() == trimmed.toLowerCase()) &&
        !_defaultCategories
            .any((item) => item.toLowerCase() == trimmed.toLowerCase())) {
      saved.add(trimmed);
      await _box.put(_categoriesKey, saved);
    }
  }

  String getUsername() => getUserProfile().displayName;

  Future<void> setUsername(String username) async {
    final trimmed = username.trim();
    if (trimmed.isEmpty) return;
    await saveUserProfile(getUserProfile().copyWith(fullName: trimmed));
  }

  UserProfile getUserProfile() {
    final legacyName = (_box.get(_usernameKey) ?? <String>['Productivity Hero'])
        .cast<String>();
    final fallbackName =
        legacyName.isNotEmpty && legacyName.first.trim().isNotEmpty
            ? legacyName.first.trim()
            : 'Productivity Hero';
    final raw = _box.get(_userProfileKey);
    if (raw == null) return UserProfile.defaults(fullName: fallbackName);
    return UserProfile.fromStorageList(raw.cast<dynamic>(),
        fallbackName: fallbackName);
  }

  Future<void> saveUserProfile(UserProfile profile) async {
    final previous = getUserProfile();
    final trimmed = profile.copyWith(
      fullName: profile.fullName.trim().isEmpty
          ? previous.displayName
          : profile.fullName.trim(),
      nickname: profile.nickname.trim(),
      bio: profile.bio.trim(),
      occupation: profile.occupation.trim(),
      birthday: profile.birthday.trim(),
      favoriteTheme: profile.favoriteTheme.trim().isEmpty
          ? 'Calm'
          : profile.favoriteTheme.trim(),
      avatarBorderStyle: profile.avatarBorderStyle.trim().isEmpty
          ? _avatarFrameForAchievement(
              getLifetimeProductivityStats().totalPoints)
          : profile.avatarBorderStyle.trim(),
      profilePhotoPath: profile.profilePhotoPath.trim(),
      photoHistory: _mergedPhotoHistory(previous, profile),
    );
    await _box.put(_userProfileKey, trimmed.toStorageList());
    await _box.put(_usernameKey, <String>[trimmed.displayName]);
    await _box.put(_dashboardThemeKey,
        <String>[_themeStorageKeyForLabel(trimmed.favoriteTheme)]);
    await _logProfileUpdate(previous, trimmed);
    await _syncAutoJourneyForDate(DateTime.now());
  }

  Future<void> removeProfilePhoto() async {
    final profile = getUserProfile();
    await saveUserProfile(profile.copyWith(profilePhotoPath: ''));
  }

  List<String> _mergedPhotoHistory(UserProfile previous, UserProfile next) {
    final history = <String>[...previous.photoHistory];
    final previousPhoto = previous.profilePhotoPath.trim();
    if (previousPhoto.isNotEmpty &&
        previousPhoto != next.profilePhotoPath.trim() &&
        !history.contains(previousPhoto)) {
      history.insert(0, previousPhoto);
    }
    return history.take(12).toList();
  }

  Future<void> _logProfileUpdate(UserProfile previous, UserProfile next) async {
    final changes = <String>[];
    if (previous.profilePhotoPath.trim() != next.profilePhotoPath.trim()) {
      changes.add(next.profilePhotoPath.trim().isEmpty
          ? '🗑️ Removed profile picture'
          : '📸 Updated profile picture');
    }
    if (previous.displayName != next.displayName ||
        previous.nickname != next.nickname) {
      changes.add('👤 Updated profile identity');
    }
    if (previous.bio != next.bio) changes.add('😊 Changed bio');
    if (previous.occupation != next.occupation) {
      changes.add('💼 Updated occupation');
    }
    if (previous.favoriteTheme != next.favoriteTheme ||
        previous.avatarBorderStyle != next.avatarBorderStyle) {
      changes.add('🎨 Updated profile style');
    }
    if (changes.isEmpty) return;

    final now = DateTime.now();
    final entry = JourneyEntry(
      id: 'profile_${now.microsecondsSinceEpoch}',
      date: now,
      type: 'Profile update',
      title: 'Profile updated',
      description: changes.join('\n'),
      colorValue: 0xFF8E24AA,
      imageUrl: next.profilePhotoPath.trim().isEmpty
          ? null
          : next.profilePhotoPath.trim(),
    );
    await saveJourneyEntry(entry);
  }

  String _avatarFrameForAchievement(int points) {
    if (points >= 100000) return 'Animated Rainbow';
    if (points >= 50000) return 'Golden Frame';
    if (points >= 25000) return 'Purple Aura';
    if (points >= 10000) return 'Green Ring';
    if (points >= 5000) return 'Blue Glow';
    return 'Silver';
  }

  String _themeStorageKeyForLabel(String label) {
    final normalized = label.trim().toLowerCase();
    for (final theme in DashboardThemeType.values) {
      if (theme.label.toLowerCase() == normalized ||
          theme.storageKey.toLowerCase() == normalized) {
        return theme.storageKey;
      }
    }
    return DashboardThemeType.calm.storageKey;
  }

  String _journalKey(DateTime date) {
    return '$_journalPrefix${_formatKey(date)}';
  }

  Map<String, dynamic>? getJournalDraft(DateTime date) {
    final stored = _box.get('__draft_journal_${_formatKey(date)}');
    return stored == null || stored.isEmpty
        ? null
        : Map<String, dynamic>.from(stored.first as Map);
  }

  Future<void> saveJournalDraft(DateTime date, String text, String mood) =>
      _box.put('__draft_journal_${_formatKey(date)}', [
        {'text': text, 'mood': mood}
      ]);

  Future<void> clearJournalDraft(DateTime date) =>
      _box.delete('__draft_journal_${_formatKey(date)}');

  int getStartScreen() {
    final value = _box.get('__start_screen__');
    final index = value == null || value.isEmpty ? 0 : value.first;
    return index is int && index >= 0 && index < 4 ? index : 0;
  }

  Future<void> setStartScreen(int index) =>
      _box.put('__start_screen__', [index.clamp(0, 3)]);

  JournalEntry? getJournalEntryForDate(DateTime date) {
    final raw = _box.get(_journalKey(date));
    if (raw == null) return null;
    return JournalEntry.fromStorageList(
        raw.cast<dynamic>(), DateTime(date.year, date.month, date.day));
  }

  Future<void> saveJournalEntry(JournalEntry entry) async {
    final day = DateTime(entry.date.year, entry.date.month, entry.date.day);
    await _box.put(_journalKey(day), entry.toStorageList());
    await recalculateProductivitySnapshotForDate(day);
  }

  Future<void> deleteJournalEntry(DateTime date) async {
    final day = DateTime(date.year, date.month, date.day);
    await _box.delete(_journalKey(day));
    await recalculateProductivitySnapshotForDate(day);
  }

  List<JournalEntry> getAllJournalEntries() {
    final entries = <JournalEntry>[];

    for (final key in _box.keys) {
      if (key is! String || !key.startsWith(_journalPrefix)) continue;
      final dateText = key.substring(_journalPrefix.length);
      final parsedDate = DateTime.tryParse(dateText);
      final raw = _box.get(key);
      if (parsedDate == null || raw == null) continue;
      entries
          .add(JournalEntry.fromStorageList(raw.cast<dynamic>(), parsedDate));
    }

    entries.sort((a, b) => b.date.compareTo(a.date));
    return entries;
  }

  String _journeyKey(String id) {
    return '$_journeyPrefix$id';
  }

  Future<void> saveJourneyEntry(JourneyEntry entry) async {
    await _box.put(_journeyKey(entry.id), entry.toStorageList());
    if (!entry.isAutoDailySummary) {
      await _syncAutoJourneyForDate(entry.date);
    }
  }

  Future<void> deleteJourneyEntry(String id) async {
    final key = _journeyKey(id);
    final raw = _box.get(key);
    final entry = raw == null
        ? null
        : JourneyEntry.fromStorageList(raw.cast<dynamic>(), DateTime.now());
    await _box.delete(key);
    if (entry != null && !entry.isAutoDailySummary) {
      await _syncAutoJourneyForDate(entry.date);
    }
  }

  List<JourneyEntry> getAllJourneyEntries() {
    final entries = <JourneyEntry>[];

    for (final key in _box.keys) {
      if (key is! String || !key.startsWith(_journeyPrefix)) continue;
      final raw = _box.get(key);
      if (raw == null) continue;
      entries.add(
          JourneyEntry.fromStorageList(raw.cast<dynamic>(), DateTime.now()));
    }

    entries.sort((a, b) => b.date.compareTo(a.date));
    return entries;
  }

  DashboardThemeType getDashboardTheme() {
    if (getFollowSystemTheme()) {
      return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
              Brightness.dark
          ? DashboardThemeType.dark
          : DashboardThemeType.calm;
    }
    final stored = _box.get(_dashboardThemeKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return dashboardThemeTypeFromStorage(
        firstValue is String ? firstValue : null);
  }

  Future<void> setDashboardTheme(DashboardThemeType theme) async {
    await _box.put(_dashboardThemeKey, <String>[theme.storageKey]);
  }

  DashboardPaletteType getDashboardPalette() {
    final stored = _box.get(_dashboardPaletteKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return dashboardPaletteTypeFromStorage(
        firstValue is String ? firstValue : null);
  }

  Future<void> setDashboardPalette(DashboardPaletteType palette) async {
    await _box.put(_dashboardPaletteKey, <String>[palette.storageKey]);
  }

  AppFontFamily getAppFontFamily() {
    final stored = _box.get(_appFontFamilyKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return appFontFamilyFromStorage(firstValue is String ? firstValue : null);
  }

  Future<void> setAppFontFamily(AppFontFamily font) async {
    await _box.put(_appFontFamilyKey, <String>[font.storageKey]);
  }

  AppFontScale getAppFontScale() {
    final stored = _box.get(_appFontScaleKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return appFontScaleFromStorage(firstValue is String ? firstValue : null);
  }

  Future<void> setAppFontScale(AppFontScale scale) async {
    await _box.put(_appFontScaleKey, <String>[scale.storageKey]);
  }

  AppFontWeightChoice getAppFontWeight() {
    final stored = _box.get(_appFontWeightKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return appFontWeightFromStorage(firstValue is String ? firstValue : null);
  }

  Future<void> setAppFontWeight(AppFontWeightChoice weight) async {
    await _box.put(_appFontWeightKey, <String>[weight.storageKey]);
  }

  DashboardLayoutStyle getDashboardLayoutStyle() {
    final stored = _box.get(_dashboardLayoutStyleKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return dashboardLayoutStyleFromStorage(
        firstValue is String ? firstValue : null);
  }

  Future<void> setDashboardLayoutStyle(DashboardLayoutStyle layout) async {
    await _box.put(_dashboardLayoutStyleKey, <String>[layout.storageKey]);
  }

  DashboardCardAnimationStyle getDashboardCardAnimationStyle() {
    final stored = _box.get(_dashboardCardAnimationKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return dashboardCardAnimationStyleFromStorage(
        firstValue is String ? firstValue : null);
  }

  Future<void> setDashboardCardAnimationStyle(
      DashboardCardAnimationStyle animation) async {
    await _box.put(_dashboardCardAnimationKey, <String>[animation.storageKey]);
  }

  DashboardAnimationSpeed getDashboardAnimationSpeed() {
    final stored = _box.get(_dashboardAnimationSpeedKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return dashboardAnimationSpeedFromStorage(
        firstValue is String ? firstValue : null);
  }

  Future<void> setDashboardAnimationSpeed(DashboardAnimationSpeed speed) async {
    await _box.put(_dashboardAnimationSpeedKey, <String>[speed.storageKey]);
  }

  DashboardChartStyle getDashboardChartStyle() {
    final stored = _box.get(_dashboardChartStyleKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return dashboardChartStyleFromStorage(
        firstValue is String ? firstValue : null);
  }

  Future<void> setDashboardChartStyle(DashboardChartStyle chartStyle) async {
    await _box.put(_dashboardChartStyleKey, <String>[chartStyle.storageKey]);
  }

  DashboardIconPack getDashboardIconPack() {
    final stored = _box.get(_dashboardIconPackKey);
    final firstValue = stored == null || stored.isEmpty ? null : stored.first;
    return dashboardIconPackFromStorage(
        firstValue is String ? firstValue : null);
  }

  Future<void> setDashboardIconPack(DashboardIconPack iconPack) async {
    await _box.put(_dashboardIconPackKey, <String>[iconPack.storageKey]);
  }

  bool _getBoolPreference(String key) {
    final stored = _box.get(key);
    if (stored == null || stored.isEmpty) return false;
    return stored.first == true;
  }

  bool getFollowSystemTheme() => _getBoolPreference(_followSystemThemeKey);

  Future<void> setFollowSystemTheme(bool value) async {
    await _box.put(_followSystemThemeKey, <dynamic>[value]);
  }

  bool getAutoDayNight() => _getBoolPreference(_autoDayNightKey);

  Future<void> setAutoDayNight(bool value) async {
    await _box.put(_autoDayNightKey, <dynamic>[value]);
  }

  bool getAdaptiveColors() => _getBoolPreference(_adaptiveColorsKey);

  Future<void> setAdaptiveColors(bool value) async {
    await _box.put(_adaptiveColorsKey, <dynamic>[value]);
  }

  List<String> getDelegates() {
    return (_box.get(_delegatesKey) ?? <String>[]).cast<String>().toList();
  }

  Future<void> addDelegate(String delegate) async {
    final trimmed = delegate.trim();
    if (trimmed.isEmpty) return;

    final saved =
        (_box.get(_delegatesKey) ?? <String>[]).cast<String>().toList();
    if (!saved.any((item) => item.toLowerCase() == trimmed.toLowerCase())) {
      saved.add(trimmed);
      await _box.put(_delegatesKey, saved);
    }
  }

  Future<void> addTask(DateTime date, Task task) =>
      _serializeTaskWrites(() => _addTask(date, task));

  Future<void> _addTask(DateTime date, Task task) async {
    final key = _formatKey(date);
    final tasks = _storedTasksForDate(date);
    final normalizedTask = _withNormalizedTaskName(task);
    final index =
        tasks.indexWhere((existing) => existing.id == normalizedTask.id);
    if (index >= 0) {
      tasks[index] = normalizedTask;
    } else {
      tasks.add(normalizedTask);
    }
    await _putTasksForKey(key, tasks);
    await recalculateProductivitySnapshotForDate(date);
    await _syncCloudUpsert(normalizedTask);
  }

  Future<void> updateTask(DateTime date, int index, Task task) =>
      _serializeTaskWrites(() => _updateTask(date, index, task));

  Future<void> _updateTask(DateTime date, int index, Task task) async {
    final normalizedTask = _withNormalizedTaskName(task);
    if (normalizedTask.repeatTask) {
      await _updateRecurringTaskForCurrentOccurrence(normalizedTask);
      await recalculateProductivitySnapshotForDate(DateTime.now());
      return;
    }

    final key = _formatKey(date);
    final tasks = _storedTasksForDate(date);
    // The caller's list position can become stale while an editor is open.
    final targetIndex =
        tasks.indexWhere((item) => item.id == normalizedTask.id);
    if (targetIndex < 0) return;

    tasks[targetIndex] = normalizedTask;
    await _putTasksForKey(key, tasks);
    await recalculateProductivitySnapshotForDate(date);

    await _handleRecurringIfNeeded(updated: normalizedTask);
    await _syncCloudUpsert(normalizedTask);
  }

  Future<void> deleteTask(DateTime date, int index) =>
      _serializeTaskWrites(() => _deleteTask(date, index));

  Future<void> _deleteTask(DateTime date, int index) async {
    final key = _formatKey(date);
    final tasks = _storedTasksForDate(date);
    if (index < 0 || index >= tasks.length) return;
    final deletedTask = tasks.removeAt(index);
    await _putTasksForKey(key, tasks, dedupeRecurring: false);
    await recalculateProductivitySnapshotForDate(date);
    await _syncCloudDelete(deletedTask);
  }

  Future<void> toggleTaskStatus(DateTime date, int index) =>
      _serializeTaskWrites(() => _toggleTaskStatus(date, index));

  Future<void> _toggleTaskStatus(DateTime date, int index) async {
    final key = _formatKey(date);
    final tasks = _storedTasksForDate(date);
    if (index < 0 || index >= tasks.length) return;

    final currentTask = tasks[index];
    final nextDone = !currentTask.done;
    final updatedTask = currentTask.copyWith(
      done: nextDone,
      status: nextDone ? 'Completed' : 'In Progress',
    );

    tasks[index] = updatedTask;
    await _putTasksForKey(key, tasks);
    await recalculateProductivitySnapshotForDate(date);

    await _handleRecurringIfNeeded(updated: updatedTask);
    await _syncCloudUpsert(updatedTask);
  }

  Future<void> _handleRecurringIfNeeded({
    required Task updated,
  }) async {
    if (!updated.repeatTask || !updated.routineEnabled) return;

    if (!_isTerminalStatus(updated.status)) return;

    final nextDueDate =
        _computeNextDueDate(updated.dueDate, updated.repeatFrequency);
    if (nextDueDate == null) return;

    final nextKey = _formatKey(nextDueDate);
    final nextDateTasks = _storedTasksForDate(nextDueDate);

    var nextOccurrence = updated.copyWith(
      newOccurrence: true,
      id: _recurringOccurrenceId(updated, nextKey),
      dueDate: nextDueDate,
      done: false,
      status: 'Not Updated',
    );

    final existingIndex = nextDateTasks.indexWhere(
      (task) => _isSameRecurringTaskIdentity(task, nextOccurrence),
    );

    if (existingIndex >= 0) {
      nextOccurrence =
          _withOccurrenceIdentity(nextOccurrence, nextDateTasks[existingIndex]);
      nextDateTasks[existingIndex] = nextOccurrence;
    } else {
      nextDateTasks.add(nextOccurrence);
    }

    await _writeTaskBuckets({nextKey: nextDateTasks},
        queuedIds: {nextOccurrence.id});
  }

  bool _isTerminalStatus(String status) {
    final normalized = status.trim().toLowerCase();
    return normalized == 'completed' ||
        normalized == 'cancelled' ||
        normalized == 'missed' ||
        normalized == 'overdue';
  }

  DateTime? _computeNextDueDate(DateTime dueDate, String? repeatFrequency) {
    switch (_normalizedRepeatFrequency(repeatFrequency)) {
      case 'daily':
        return dueDate.add(const Duration(days: 1));
      case 'weekly':
        return dueDate.add(const Duration(days: 7));
      case 'monthly':
        return DateTime(dueDate.year, dueDate.month + 1, dueDate.day);
      case 'yearly':
        return DateTime(dueDate.year + 1, dueDate.month, dueDate.day);
      default:
        return null;
    }
  }

  String _normalizedRepeatFrequency(String? repeatFrequency) {
    final normalized = (repeatFrequency ?? '').trim().toLowerCase();
    return normalized.isEmpty ? 'daily' : normalized;
  }

  bool _isSameDate(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  DateTime _currentOccurrenceDate(String? repeatFrequency, DateTime now) {
    final day = DateTime(now.year, now.month, now.day);
    switch (_normalizedRepeatFrequency(repeatFrequency)) {
      case 'daily':
        return day;
      case 'weekly':
        return day.subtract(Duration(days: day.weekday - 1)); // Monday
      case 'monthly':
        return DateTime(day.year, day.month, 1);
      case 'yearly':
        return DateTime(day.year, 1, 1);
      default:
        return day;
    }
  }

  Future<bool> _updateRecurringTaskForCurrentOccurrence(Task updated) async {
    final now = DateTime.now();
    final normalizedTask = _withNormalizedTaskName(updated);
    final occurrenceDate =
        _currentOccurrenceDate(normalizedTask.repeatFrequency, now);
    final completionTimestamp = DateTime(
      occurrenceDate.year,
      occurrenceDate.month,
      occurrenceDate.day,
      now.hour,
      now.minute,
      now.second,
      now.millisecond,
      now.microsecond,
    );
    var normalizedUpdated = normalizedTask.copyWith(
      dueDate: _isCompletedTask(normalizedTask)
          ? completionTimestamp
          : occurrenceDate,
      repeatTask: true,
    );
    final key = _formatKey(occurrenceDate);
    final tasks = _storedTasksForDate(occurrenceDate);

    final existingIndex = tasks.indexWhere(
        (task) => _isSameRecurringTaskIdentity(task, normalizedUpdated));
    normalizedUpdated = _withOccurrenceIdentity(
        normalizedUpdated, existingIndex >= 0 ? tasks[existingIndex] : null);
    if (existingIndex >= 0) {
      tasks[existingIndex] = normalizedUpdated;
    } else {
      tasks.add(normalizedUpdated);
    }

    await _putTasksForKey(key, tasks);
    await recalculateProductivitySnapshotForDate(occurrenceDate);
    await _handleRecurringIfNeeded(updated: normalizedUpdated);
    await _syncCloudUpsert(normalizedUpdated);
    return true;
  }

  Future<void> saveTaskChanges(Task original, Task updated) async {
    final saved = original.repeatTask
        ? await updateRecurringTaskSeriesByReference(original, updated)
        : await updateTaskByReference(original, updated);
    if (!saved) throw StateError('The task no longer exists.');
  }

  Future<bool> updateTaskByReference(Task original, Task updated) =>
      _serializeTaskWrites(() => _updateTaskByReference(original, updated));

  Future<bool> _updateTaskByReference(Task original, Task updated) async {
    final normalizedUpdated = _withNormalizedTaskName(updated);
    if (normalizedUpdated.repeatTask) {
      return _updateRecurringTaskForCurrentOccurrence(normalizedUpdated);
    }

    for (final key in _box.keys) {
      if (key is! String || DateTime.tryParse(key) == null) continue;

      final rawList = _box.get(key);
      if (rawList == null) continue;
      final tasks = rawList.cast<Task>().toList();

      for (int i = 0; i < tasks.length; i++) {
        final candidate = tasks[i];
        if (identical(candidate, original) ||
            _matchesTaskIdentity(candidate, original)) {
          if (_formatKey(normalizedUpdated.dueDate) != key) {
            final moved = normalizedUpdated.copyWith(
                id: candidate.id, legacyCloudId: candidate.legacyCloudId);
            await _recordTaskMove([key], moved);
            await _syncCloudUpsert(moved);
            return true;
          }
          tasks[i] = normalizedUpdated.copyWith(
              id: candidate.id, legacyCloudId: candidate.legacyCloudId);
          await _putTasksForKey(key, tasks);
          final changedDate = DateTime.parse(key);
          await recalculateProductivitySnapshotForDate(changedDate);
          await _handleRecurringIfNeeded(updated: tasks[i]);
          await _syncCloudUpsert(tasks[i]);
          return true;
        }
      }
    }

    return false;
  }

  Future<T> _serializeTaskWrites<T>(Future<T> Function() action) {
    final operation = _taskWriteQueue.then((_) => action());
    _taskWriteQueue = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  /// Persist intent first so an interrupted date edit can be replayed at startup.
  Future<void> _recordTaskMove(List<String> sources, Task updated) async {
    await _recoverPendingTaskMove();
    final target = _formatKey(updated.dueDate);
    await _box.put(_pendingTaskMoveKey,
        [sources.firstOrNull ?? target, target, updated, sources]);
    await _box.flush();
    await _recoverPendingTaskMove();
  }

  Future<void> _recoverPendingTaskMove() async {
    final intent = _box.get(_pendingTaskMoveKey);
    if (intent == null) return;
    final targetKey = intent[1] as String;
    final updated = intent[2] as Task;
    final sources = intent.length > 3
        ? (intent[3] as List).cast<String>()
        : [intent[0] as String];
    final destination = (_box.get(targetKey) ?? []).cast<Task>().toList();
    final index = destination.indexWhere((task) => task.id == updated.id);
    if (index < 0) {
      destination.add(updated);
    } else {
      destination[index] = updated;
      for (var i = destination.length - 1; i > index; i--) {
        if (destination[i].id == updated.id) destination.removeAt(i);
      }
    }
    await _box.put(targetKey, destination);
    await _box.flush();
    for (final sourceKey in sources.where((key) => key != targetKey)) {
      final source = (_box.get(sourceKey) ?? [])
          .cast<Task>()
          .where((task) => task.id != updated.id)
          .toList();
      await _box.put(sourceKey, source);
    }
    await _box.flush();
    for (final key in {...sources, targetKey}) {
      await recalculateProductivitySnapshotForDate(DateTime.parse(key));
    }
    await _box.delete(_pendingTaskMoveKey);
    await _box.flush();
  }

  Future<bool> deleteTaskByReference(Task original) =>
      _serializeTaskWrites(() => _deleteTaskByReference(original));

  Future<bool> _deleteTaskByReference(Task original) async {
    for (final key in _box.keys) {
      if (key is! String || DateTime.tryParse(key) == null) continue;

      final rawList = _box.get(key);
      if (rawList == null) continue;
      final tasks = rawList.cast<Task>().toList();

      for (int i = 0; i < tasks.length; i++) {
        final candidate = tasks[i];
        if (identical(candidate, original) ||
            _matchesTaskIdentity(candidate, original)) {
          tasks.removeAt(i);
          await _putTasksForKey(key, tasks);
          final changedDate = DateTime.parse(key);
          await recalculateProductivitySnapshotForDate(changedDate);
          await _syncCloudDelete(candidate);
          return true;
        }
      }
    }

    return false;
  }

  Future<bool> updateRecurringTaskSeriesByReference(
          Task original, Task updated) =>
      _serializeTaskWrites(
          () => _updateRecurringTaskSeriesByReference(original, updated));

  Future<bool> _updateRecurringTaskSeriesByReference(
      Task original, Task updated) async {
    if (!original.repeatTask || !updated.repeatTask) return false;

    final normalizedUpdated =
        _withNormalizedTaskName(updated.copyWith(repeatTask: true));
    final buckets = <String, List<Task>>{};
    final changedIds = <String>{};

    for (final key in _box.keys) {
      if (key is! String || DateTime.tryParse(key) == null) continue;

      final rawList = _box.get(key);
      if (rawList == null) continue;
      final tasks = rawList.cast<Task>().toList();
      var listChanged = false;

      for (int i = 0; i < tasks.length; i++) {
        final candidate = tasks[i];
        if (_isSameRecurringSeriesIdentity(candidate, original)) {
          tasks[i] =
              _withOccurrenceIdentity(normalizedUpdated, candidate).copyWith(
            dueDate: candidate.dueDate,
            done: candidate.done,
            status: candidate.status,
            hourSlot: candidate.hourSlot,
            routineEnabled: candidate.routineEnabled,
          );
          changedIds.add(tasks[i].id);
          listChanged = true;
        }
      }

      if (listChanged) {
        buckets[key] = tasks;
      }
    }

    if (buckets.isEmpty) return false;
    await _writeTaskBuckets(buckets, queuedIds: changedIds);
    for (final key in buckets.keys) {
      await recalculateProductivitySnapshotForDate(DateTime.parse(key));
    }

    if (normalizedUpdated.routineEnabled) {
      await _ensureCurrentRecurringOccurrenceEnabled(normalizedUpdated);
    }

    return true;
  }

  Future<bool> setRecurringTaskEnabledByReference(
          Task original, bool enabled) =>
      _serializeTaskWrites(
          () => _setRecurringTaskEnabledByReference(original, enabled));

  Future<bool> _setRecurringTaskEnabledByReference(
      Task original, bool enabled) async {
    if (!original.repeatTask) return false;

    final buckets = <String, List<Task>>{};
    final changedIds = <String>{};
    for (final key in _box.keys) {
      if (key is! String || DateTime.tryParse(key) == null) continue;

      final rawList = _box.get(key);
      if (rawList == null) continue;
      final tasks = rawList.cast<Task>().toList();
      var listChanged = false;

      for (int i = 0; i < tasks.length; i++) {
        final candidate = tasks[i];
        if (_isSameRecurringSeriesIdentity(candidate, original)) {
          tasks[i] = candidate.copyWith(routineEnabled: enabled);
          changedIds.add(tasks[i].id);
          listChanged = true;
        }
      }

      if (listChanged) {
        buckets[key] = tasks;
      }
    }

    if (buckets.isEmpty) return false;
    await _writeTaskBuckets(buckets, queuedIds: changedIds);
    for (final key in buckets.keys) {
      await recalculateProductivitySnapshotForDate(DateTime.parse(key));
    }

    if (enabled) {
      await _ensureCurrentRecurringOccurrenceEnabled(original);
    }

    return true;
  }

  Future<void> _ensureCurrentRecurringOccurrenceEnabled(Task original) async {
    final occurrenceDate =
        _currentOccurrenceDate(original.repeatFrequency, DateTime.now());
    final key = _formatKey(occurrenceDate);
    final tasks = _storedTasksForDate(occurrenceDate);
    final occurrence = _withNormalizedTaskName(
      original.copyWith(
        newOccurrence: true,
        id: _recurringOccurrenceId(original, key),
        dueDate: occurrenceDate,
        done: false,
        status: 'Not Updated',
        repeatTask: true,
        routineEnabled: true,
      ),
    );

    final existingIndex = tasks
        .indexWhere((task) => _isSameRecurringTaskIdentity(task, occurrence));
    if (existingIndex >= 0) {
      tasks[existingIndex] =
          tasks[existingIndex].copyWith(routineEnabled: true);
    } else {
      tasks.add(occurrence);
    }

    final changed = existingIndex >= 0 ? tasks[existingIndex] : occurrence;
    await _writeTaskBuckets({key: tasks}, queuedIds: {changed.id});
    await recalculateProductivitySnapshotForDate(occurrenceDate);
  }

  bool _matchesTaskIdentity(Task a, Task b) {
    return a.id == b.id;
  }

  String _recurringOccurrenceId(Task template, String day) =>
      '${template.id.replaceFirst(_occurrenceIdSuffix, '')}:occ:$day';

  Task _withOccurrenceIdentity(Task task, Task? existing) => task.copyWith(
        newOccurrence: true,
        id: existing?.id,
        legacyCloudId: existing?.legacyCloudId,
      );

  bool _isSameRecurringSeriesIdentity(Task a, Task b) {
    return a.repeatTask &&
        b.repeatTask &&
        a.task.trim().toLowerCase() == b.task.trim().toLowerCase() &&
        a.category.trim().toLowerCase() == b.category.trim().toLowerCase() &&
        _normalizedRepeatFrequency(a.repeatFrequency) ==
            _normalizedRepeatFrequency(b.repeatFrequency);
  }

  bool _isSameRecurringTaskIdentity(Task a, Task b) {
    return a.repeatTask &&
        b.repeatTask &&
        a.task.trim().toLowerCase() == b.task.trim().toLowerCase() &&
        a.category.trim().toLowerCase() == b.category.trim().toLowerCase() &&
        _normalizedRepeatFrequency(a.repeatFrequency) ==
            _normalizedRepeatFrequency(b.repeatFrequency) &&
        _isSameDate(a.dueDate, b.dueDate);
  }

  String _productivityKey(DateTime date) {
    return '$_productivityPrefix${_formatKey(date)}';
  }

  ProductivitySnapshot getProductivitySnapshotForDate(DateTime date) {
    final raw = _box.get(_productivityKey(date));
    if (raw == null) return calculateProductivitySnapshotForDate(date);
    return ProductivitySnapshot.fromStorageList(raw.cast<dynamic>());
  }

  List<ProductivitySnapshot> getProductivitySnapshots() {
    final snapshots = <ProductivitySnapshot>[];
    for (final key in _box.keys) {
      if (key is! String || !key.startsWith(_productivityPrefix)) continue;
      final raw = _box.get(key);
      if (raw == null) continue;
      snapshots.add(ProductivitySnapshot.fromStorageList(raw.cast<dynamic>()));
    }
    snapshots.sort((a, b) => a.date.compareTo(b.date));
    return snapshots;
  }

  LifetimeProductivityStats getLifetimeProductivityStats() {
    return LifetimeProductivityStats.fromSnapshots(getProductivitySnapshots());
  }

  String _instructionKey(String id) => '$_instructionPrefix$id';

  List<InstructionRule> getInstructions() {
    final instructions = <InstructionRule>[];
    for (final key in _box.keys) {
      if (key is! String || !key.startsWith(_instructionPrefix)) continue;
      final raw = _box.get(key);
      if (raw == null) continue;
      final instruction = InstructionRule.fromStorageList(raw.cast<dynamic>());
      if (!instruction.archived) instructions.add(instruction);
    }
    instructions.sort((a, b) {
      if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return instructions;
  }

  List<InstructionRule> getStandaloneInstructions() {
    return getInstructions()
        .where((instruction) => instruction.isStandalone)
        .toList();
  }

  List<InstructionRule> getTaskLinkedInstructions() {
    return getInstructions()
        .where((instruction) => instruction.isTaskLinked)
        .toList();
  }

  Future<void> saveInstruction(InstructionRule instruction) async {
    await _box.put(
        _instructionKey(instruction.id), instruction.toStorageList());
  }

  Future<void> deleteInstruction(String id) async {
    final raw = _box.get(_instructionKey(id));
    if (raw == null) return;
    final instruction = InstructionRule.fromStorageList(raw.cast<dynamic>());
    await saveInstruction(instruction.copyWith(archived: true, enabled: false));
  }

  Future<void> setInstructionEnabled(
      InstructionRule instruction, bool enabled) async {
    await saveInstruction(instruction.copyWith(enabled: enabled));
  }

  InstructionHistoryEntry? instructionEntryForDate(
      InstructionRule instruction, DateTime date) {
    final occurrence = _instructionOccurrenceDate(instruction, date);
    for (final entry in instruction.history) {
      if (_isSameDate(
          _instructionOccurrenceDate(instruction, entry.date), occurrence)) {
        return entry;
      }
    }
    return null;
  }

  Future<void> updateInstructionStatus(
      InstructionRule instruction, DateTime date, String status,
      {String note = '',
      InstructionLevel? level,
      InstructionOption? option,
      List<InstructionOption> options = const []}) async {
    final occurrence = _instructionOccurrenceDate(instruction, date);
    final updatedHistory = instruction.history
        .where((entry) => !_isSameDate(
            _instructionOccurrenceDate(instruction, entry.date), occurrence))
        .toList();
    final followed = status == InstructionHistoryEntry.statusFollowed;
    final selectedLevel = followed ? level : null;
    final selectedOptions = followed
        ? (options.isNotEmpty ? options : [if (option != null) option])
        : <InstructionOption>[];
    final selectedOption =
        selectedOptions.isNotEmpty ? selectedOptions.first : null;
    updatedHistory.add(
      InstructionHistoryEntry(
        date: occurrence,
        status: status,
        bonusPoints: followed
            ? (selectedLevel?.bonusPoints ??
                selectedOptions.fold<int>(
                    0, (sum, item) => sum + item.bonusPoints))
            : 0,
        pointsEarned: followed
            ? (selectedLevel?.pointsEarned ??
                selectedOptions.fold<int>(
                    0, (sum, item) => sum + item.pointsEarned))
            : 0,
        note: note.trim(),
        levelId: selectedLevel?.id ?? '',
        levelName: selectedLevel?.name ?? '',
        completedTarget: selectedLevel?.target ?? 0,
        unit: selectedLevel?.unit ?? instruction.unit,
        optionId: selectedOption?.id ?? '',
        optionName: selectedOption?.name ?? '',
        optionEmoji: selectedOption?.emoji ?? '',
        selectedOptions: selectedOptions,
      ),
    );
    await saveInstruction(instruction.copyWith(history: updatedHistory));
    await recalculateProductivitySnapshotForDate(occurrence);
  }

  DateTime _instructionOccurrenceDate(
      InstructionRule instruction, DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    switch (instruction.repeatType.trim().toLowerCase()) {
      case 'weekly':
        return day.subtract(Duration(days: day.weekday - 1));
      case 'monthly':
        return DateTime(day.year, day.month, 1);
      case 'yearly':
        return DateTime(day.year, 1, 1);
      case 'one-time':
        return DateTime(instruction.createdAt.year, instruction.createdAt.month,
            instruction.createdAt.day);
      case 'daily':
      default:
        return day;
    }
  }

  DateTime? _previousInstructionOccurrence(
      InstructionRule instruction, DateTime occurrence) {
    switch (instruction.repeatType.trim().toLowerCase()) {
      case 'daily':
        return occurrence.subtract(const Duration(days: 1));
      case 'weekly':
        return occurrence.subtract(const Duration(days: 7));
      case 'monthly':
        return DateTime(occurrence.year, occurrence.month - 1, 1);
      case 'yearly':
        return DateTime(occurrence.year - 1, 1, 1);
      default:
        return null;
    }
  }

  int instructionCurrentStreak(InstructionRule instruction, DateTime date) {
    if (!instruction.enabled || !instruction.streakTracking) return 0;
    final followedOccurrences = instruction.history
        .where((entry) => entry.followed)
        .map((entry) => _instructionOccurrenceDate(instruction, entry.date))
        .toSet();
    final currentOccurrence = _instructionOccurrenceDate(instruction, date);
    var cursor = followedOccurrences.contains(currentOccurrence)
        ? currentOccurrence
        : _previousInstructionOccurrence(instruction, currentOccurrence);
    var streak = 0;
    while (cursor != null && followedOccurrences.contains(cursor)) {
      streak++;
      cursor = _previousInstructionOccurrence(instruction, cursor);
    }
    return streak;
  }

  int instructionBestStreak(InstructionRule instruction) {
    final followed = instruction.history
        .where((entry) => entry.followed)
        .map((entry) => _instructionOccurrenceDate(instruction, entry.date))
        .toList()
      ..sort();
    var best = 0;
    var current = 0;
    DateTime? previous;
    for (final occurrence in followed) {
      final expected = previous == null
          ? null
          : _previousInstructionOccurrence(instruction, occurrence);
      current = previous != null &&
              expected != null &&
              _isSameDate(expected, previous)
          ? current + 1
          : 1;
      if (current > best) best = current;
      previous = occurrence;
    }
    return best;
  }

  int instructionBonusForDate(DateTime date, {bool standaloneOnly = false}) {
    var total = 0;
    final instructions =
        standaloneOnly ? getStandaloneInstructions() : getInstructions();
    for (final instruction in instructions) {
      final entry = instructionEntryForDate(instruction, date);
      if (instruction.enabled && entry != null && entry.followed) {
        total += entry.bonusPoints;
      }
    }
    return total;
  }

  String _rewardLedgerKey(String id) => '$_rewardLedgerPrefix$id';
  String _rewardGoalKey(String id) => '$_rewardGoalPrefix$id';

  List<RewardLedgerEntry> getRewardLedgerEntries() {
    final entries = <RewardLedgerEntry>[];
    for (final key in _box.keys) {
      if (key is! String || !key.startsWith(_rewardLedgerPrefix)) continue;
      final raw = _box.get(key);
      if (raw == null) continue;
      entries.add(RewardLedgerEntry.fromStorageList(raw.cast<dynamic>()));
    }
    entries.sort((a, b) => b.date.compareTo(a.date));
    return entries;
  }

  List<RewardGoal> getRewardGoals() {
    final goals = <RewardGoal>[];
    for (final key in _box.keys) {
      if (key is! String || !key.startsWith(_rewardGoalPrefix)) continue;
      final raw = _box.get(key);
      if (raw == null) continue;
      goals.add(RewardGoal.fromStorageList(raw.cast<dynamic>()));
    }
    goals.sort((a, b) {
      if (a.isAchieved != b.isAchieved) return a.isAchieved ? 1 : -1;
      return a.createdAt.compareTo(b.createdAt);
    });
    return goals;
  }

  RewardMoneySummary getRewardMoneySummary() {
    final totalPoints = getLifetimeProductivityStats().totalPoints;
    final earnedRupees = totalPoints ~/ rewardPointsPerRupee;
    final ledger = getRewardLedgerEntries();
    final withdrawn = ledger
        .where((entry) => entry.type == RewardLedgerEntry.typeWithdrawal)
        .fold<int>(0, (sum, entry) => sum + entry.amountRupees);
    final goalFunded = ledger
        .where((entry) => entry.type == RewardLedgerEntry.typeGoalFunding)
        .fold<int>(0, (sum, entry) => sum + entry.amountRupees);
    return RewardMoneySummary(
      totalPoints: totalPoints,
      earnedRupees: earnedRupees,
      withdrawnRupees: withdrawn,
      goalFundedRupees: goalFunded,
      ledger: ledger,
      goals: getRewardGoals(),
    );
  }

  Future<void> saveRewardGoal(RewardGoal goal) async {
    final existingRaw = _box.get(_rewardGoalKey(goal.id));
    final existing = existingRaw == null
        ? null
        : RewardGoal.fromStorageList(existingRaw.cast<dynamic>());
    var updated = _normalizeRewardGoal(goal);
    final history = [...updated.history];
    if (existing == null) {
      history.add(RewardGoalHistoryEntry(
          date: DateTime.now(), title: 'Goal created', note: updated.name));
    } else {
      if (existing.imagePath != updated.imagePath ||
          existing.galleryImages.length != updated.galleryImages.length) {
        history.add(RewardGoalHistoryEntry(
            date: DateTime.now(), title: 'Goal image updated'));
      }
      if (existing.effectiveStatus != updated.effectiveStatus) {
        history.add(RewardGoalHistoryEntry(
            date: DateTime.now(),
            title: 'Status changed',
            note: updated.effectiveStatus));
      }
      if (!existing.isAchieved && updated.isAchieved) {
        history.add(RewardGoalHistoryEntry(
            date: DateTime.now(),
            title: '🎉 Goal achieved',
            note: updated.name));
      }
    }
    updated = updated.copyWith(history: history);
    await _box.put(_rewardGoalKey(updated.id), updated.toStorageList());
  }

  Future<void> deleteRewardGoal(String id) async {
    await _box.delete(_rewardGoalKey(id));
  }

  RewardGoal _normalizeRewardGoal(RewardGoal goal) {
    if (goal.targetAmountRupees > 0 &&
        goal.savedAmountRupees >= goal.targetAmountRupees) {
      return goal.copyWith(
          status: RewardGoal.statusAchieved,
          completedAt: goal.completedAt ?? DateTime.now());
    }
    return goal;
  }

  Future<void> withdrawRewardMoney({
    required int amountRupees,
    required String reason,
    String goalId = '',
    String goalName = '',
    String note = '',
    DateTime? date,
  }) async {
    final cleanAmount = amountRupees.clamp(0, 1 << 31).toInt();
    if (cleanAmount <= 0) {
      throw ArgumentError('Enter an amount greater than zero.');
    }
    final summary = getRewardMoneySummary();
    if (cleanAmount > summary.availableRupees) {
      throw ArgumentError('Not enough reward balance available.');
    }
    final entry = RewardLedgerEntry(
      id: 'reward_${DateTime.now().microsecondsSinceEpoch}',
      date: date ?? DateTime.now(),
      type: RewardLedgerEntry.typeWithdrawal,
      amountRupees: cleanAmount,
      reason: reason.trim().isEmpty ? 'Reward used' : reason.trim(),
      goalId: goalId,
      goalName: goalName,
      note: note.trim(),
      balanceAfter: summary.availableRupees - cleanAmount,
    );
    await _box.put(_rewardLedgerKey(entry.id), entry.toStorageList());
  }

  Future<void> fundRewardGoal({
    required RewardGoal goal,
    required int amountRupees,
    String note = '',
  }) async {
    final cleanAmount = amountRupees.clamp(0, 1 << 31).toInt();
    if (cleanAmount <= 0) {
      throw ArgumentError('Enter an amount greater than zero.');
    }
    final summary = getRewardMoneySummary();
    if (cleanAmount > summary.availableRupees) {
      throw ArgumentError('Not enough reward balance available.');
    }
    final amountToApply =
        cleanAmount.clamp(0, goal.remainingAmountRupees).toInt();
    if (amountToApply <= 0) return;
    final newSavedAmount = goal.savedAmountRupees + amountToApply;
    final history = [
      ...goal.history,
      RewardGoalHistoryEntry(
        date: DateTime.now(),
        title: '+ ₹$amountToApply added from reward balance',
        amountRupees: amountToApply,
        note: note.trim(),
      ),
      if (goal.targetAmountRupees > 0 &&
          newSavedAmount >= goal.targetAmountRupees &&
          !goal.isAchieved)
        RewardGoalHistoryEntry(
            date: DateTime.now(), title: '🎉 Goal achieved', note: goal.name),
    ];
    final updatedGoal = _normalizeRewardGoal(
      goal.copyWith(
        savedAmountRupees: newSavedAmount,
        status: goal.targetAmountRupees > 0 &&
                newSavedAmount >= goal.targetAmountRupees
            ? RewardGoal.statusAchieved
            : goal.status,
        completedAt: goal.targetAmountRupees > 0 &&
                newSavedAmount >= goal.targetAmountRupees
            ? (goal.completedAt ?? DateTime.now())
            : goal.completedAt,
        history: history,
      ),
    );
    final entry = RewardLedgerEntry(
      id: 'reward_${DateTime.now().microsecondsSinceEpoch}',
      date: DateTime.now(),
      type: RewardLedgerEntry.typeGoalFunding,
      amountRupees: amountToApply,
      reason: 'Added to reward goal',
      goalId: goal.id,
      goalName: goal.name,
      note: note.trim(),
      balanceAfter: summary.availableRupees - amountToApply,
    );
    await _box.put(_rewardGoalKey(updatedGoal.id), updatedGoal.toStorageList());
    await _box.put(_rewardLedgerKey(entry.id), entry.toStorageList());
  }

  Future<void> refreshProductivitySnapshotsFromTasks() async {
    for (final date in getAllTasksByDate().keys) {
      await recalculateProductivitySnapshotForDate(date);
    }
  }

  Future<ProductivitySnapshot> recalculateProductivitySnapshotForDate(
      DateTime date) async {
    final snapshot = calculateProductivitySnapshotForDate(date);
    await _box.put(_productivityKey(date), snapshot.toStorageList());
    await _syncAutoJourneyForDate(date);
    return snapshot;
  }

  ProductivitySnapshot calculateProductivitySnapshotForDate(DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    final tasks = getTasksForDate(day);
    var bothMinutes = 0;
    var importantMinutes = 0;
    var urgentMinutes = 0;
    var neitherMinutes = 0;
    var completedTasks = 0;
    var routineCompletions = 0;
    var projectPhasesCompleted = 0;
    var basePoints = 0;
    var streakBonusPoints = 0;
    var timingBonusPoints = 0;
    final completedTaskNames = <String>[];
    final pointEvents = <ProductivityPointEvent>[];

    for (final task in tasks) {
      final phases =
          task.repeatTask ? const <TaskPhaseInfo>[] : taskSteps(task);
      if (phases.isNotEmpty) {
        final completedPhases =
            phases.where((phase) => phase.isCompleted).toList();
        if (completedPhases.isEmpty) continue;

        var taskBasePoints = 0;
        var taskRecordedMinutes = 0;
        for (final phase in completedPhases) {
          final minutes = phase.recordedMinutes;
          taskRecordedMinutes += minutes;
          taskBasePoints += _productivityPointsForFlags(
            urgent: phase.urgent,
            important: phase.important,
            recordedMinutes: minutes,
          );

          if (phase.urgent && phase.important) {
            bothMinutes += minutes;
          } else if (phase.important) {
            importantMinutes += minutes;
          } else if (phase.urgent) {
            urgentMinutes += minutes;
          } else {
            neitherMinutes += minutes;
          }
        }

        final completedPhaseCount = completedPhases.length;
        projectPhasesCompleted += completedPhaseCount;
        if (_isCompletedTask(task)) completedTasks++;
        completedTaskNames
            .add('${task.task} ($completedPhaseCount/${phases.length} phases)');

        basePoints += taskBasePoints;
        pointEvents.add(
          ProductivityPointEvent(
            title: '${task.task} Phase Progress',
            basePoints: taskBasePoints,
            streakBonusPoints: 0,
            timingBonusPoints: 0,
            pointsBonus: 0,
            totalPoints: taskBasePoints,
            reason:
                '$completedPhaseCount project phase${completedPhaseCount == 1 ? '' : 's'} completed • $taskRecordedMinutes min recorded',
          ),
        );
        continue;
      }

      final recordedMinutes = taskRecordedMinutesForDay(task);
      if (recordedMinutes <= 0) continue;

      if (task.urgent && task.important) {
        bothMinutes += recordedMinutes;
      } else if (task.important) {
        importantMinutes += recordedMinutes;
      } else if (task.urgent) {
        urgentMinutes += recordedMinutes;
      } else {
        neitherMinutes += recordedMinutes;
      }

      final taskBasePoints = _productivityPointsForTask(task, recordedMinutes);
      var taskBonusPoints = 0;
      var reason = 'Base productivity points';

      var taskTimingBonusPoints = 0;
      var taskTimingPointsBonus = 0;
      if (_isCompletedTask(task)) {
        completedTasks++;
        completedTaskNames.add(task.task);
        if (task.repeatTask) {
          if (!_isDailyJournalTask(task)) routineCompletions++;
          final streak = _routineCompletionStreakForDate(task, day);
          taskBonusPoints = _streakBonusForLength(streak);
          if (taskBonusPoints > 0) {
            reason = '$streak-day streak milestone';
          }

          final timingBonus = _routineTimingBonusForTask(task);
          taskTimingBonusPoints = timingBonus.points;
          taskTimingPointsBonus = timingBonus.xp;
          if (taskTimingBonusPoints > 0) {
            reason = reason == 'Base productivity points'
                ? timingBonus.reason
                : '$reason • ${timingBonus.reason}';
          }
        }
      }

      basePoints += taskBasePoints;
      streakBonusPoints += taskBonusPoints;
      timingBonusPoints += taskTimingBonusPoints;
      pointEvents.add(
        ProductivityPointEvent(
          title: task.repeatTask
              ? '${task.task} Completed'
              : '${task.task} Completed',
          basePoints: taskBasePoints,
          streakBonusPoints: taskBonusPoints,
          timingBonusPoints: taskTimingBonusPoints,
          pointsBonus: taskTimingPointsBonus,
          totalPoints: taskBasePoints + taskBonusPoints + taskTimingBonusPoints,
          reason: reason,
        ),
      );
    }

    for (final instruction in getInstructions()) {
      if (!instruction.enabled) continue;
      final entry = instructionEntryForDate(instruction, day);
      if (entry == null || !entry.followed) continue;
      timingBonusPoints += entry.bonusPoints;
      pointEvents.add(
        ProductivityPointEvent(
          title: '✅ Instruction followed: ${instruction.name}',
          basePoints: 0,
          streakBonusPoints: 0,
          timingBonusPoints: entry.bonusPoints,
          pointsBonus: entry.pointsEarned,
          totalPoints: entry.bonusPoints,
          reason: instruction.description.isEmpty
              ? 'Instruction bonus'
              : instruction.description,
        ),
      );
    }

    final bothHours = bothMinutes / 60.0;
    final importantHours = importantMinutes / 60.0;
    final urgentHours = urgentMinutes / 60.0;
    final neitherHours = neitherMinutes / 60.0;
    final totalHours = bothHours + importantHours + urgentHours + neitherHours;
    final totalPoints = basePoints + streakBonusPoints + timingBonusPoints;
    final score = (totalPoints / ProductivitySnapshot.maximumPoints * 100)
        .clamp(0.0, 100.0)
        .toDouble();

    return ProductivitySnapshot(
      date: day,
      bothHours: bothHours,
      importantHours: importantHours,
      urgentHours: urgentHours,
      neitherHours: neitherHours,
      totalHours: totalHours,
      totalPoints: totalPoints,
      basePoints: basePoints,
      streakBonusPoints: streakBonusPoints,
      timingBonusPoints: timingBonusPoints,
      productivityScore: score,
      rating: ProductivitySnapshot.ratingForScore(score),
      completedTasks: completedTasks,
      routineCompletions: routineCompletions,
      projectPhasesCompleted: projectPhasesCompleted,
      completedTaskNames: completedTaskNames,
      pointEvents: pointEvents,
    );
  }

  bool _isCompletedTask(Task task) {
    return task.done || task.status.trim().toLowerCase() == 'completed';
  }

  int _productivityPointsForTask(Task task, int recordedMinutes) {
    return (recordedMinutes / 60 * _productivityPointRate(task)).round();
  }

  int _productivityPointsForFlags({
    required bool urgent,
    required bool important,
    required int recordedMinutes,
  }) {
    return (recordedMinutes /
            60 *
            _productivityPointRateForFlags(
                urgent: urgent, important: important))
        .round();
  }

  int _productivityPointRateForFlags(
      {required bool urgent, required bool important}) {
    if (urgent && important) return 100;
    if (important) return 80;
    if (urgent) return 50;
    return 10;
  }

  int _productivityPointRate(Task task) {
    if (task.urgent && task.important) return 100;
    if (task.important) return 80;
    if (task.urgent) return 50;
    return 10;
  }

  _RoutineTimingBonus _routineTimingBonusForTask(Task task) {
    final schedule = _routineScheduleForTask(task);
    if (schedule == null || !_isCompletedTask(task)) {
      return const _RoutineTimingBonus.none();
    }

    var completed = (task.dueDate.hour * 60) + task.dueDate.minute;
    final start = schedule.startMinutes;
    var end = schedule.endMinutes;
    if (end < start) {
      end += 24 * 60;
      if (completed < start) completed += 24 * 60;
    }

    if (completed < start || completed > end) {
      return const _RoutineTimingBonus.none();
    }

    return _RoutineTimingBonus(
      points: schedule.bonusPoints,
      xp: (schedule.bonusPoints / 4).round(),
      reason:
          'On time within ${_formatScheduleMinutes(schedule.startMinutes)}–${_formatScheduleMinutes(schedule.endMinutes)} window',
    );
  }

  /// Scheduled time comes from schedule metadata, never the completion timestamp.
  int? getTaskScheduledStartMinutes(Task task) =>
      _routineScheduleForTask(task)?.startMinutes ??
      (task.hourSlot == null ? null : task.hourSlot! * 60);

  _RoutineSchedule? _routineScheduleForTask(Task task) {
    int? start;
    int? end;
    int? bonus;
    int? legacy;

    for (final line in task.description.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.startsWith(_scheduleStartMarker)) {
        start = _parseScheduleMinutes(
            trimmed.substring(_scheduleStartMarker.length).trim());
      } else if (trimmed.startsWith(_scheduleEndMarker)) {
        end = _parseScheduleMinutes(
            trimmed.substring(_scheduleEndMarker.length).trim());
      } else if (trimmed.startsWith(_scheduleBonusMarker)) {
        bonus = int.tryParse(
          trimmed
              .substring(_scheduleBonusMarker.length)
              .replaceAll('points', '')
              .trim(),
        );
      } else if (trimmed.startsWith(_legacyScheduledTimeMarker)) {
        legacy = _parseScheduleMinutes(
            trimmed.substring(_legacyScheduledTimeMarker.length).trim());
      }
    }

    if (start == null && end == null && legacy != null) {
      start = (legacy - 15) % (24 * 60);
      if (start < 0) start += 24 * 60;
      end = (legacy + 15) % (24 * 60);
    }

    if (start == null || end == null) return null;
    return _RoutineSchedule(
      startMinutes: start,
      endMinutes: end,
      bonusPoints: bonus ?? _defaultScheduleBonusPoints,
    );
  }

  int? _parseScheduleMinutes(String raw) {
    final parts = raw.split(':');
    if (parts.length != 2) return null;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null ||
        minute == null ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59) {
      return null;
    }
    return (hour * 60) + minute;
  }

  String _formatScheduleMinutes(int minutes) {
    final normalized = minutes % (24 * 60);
    final hour = normalized ~/ 60;
    final minute = normalized % 60;
    final period = hour >= 12 ? 'PM' : 'AM';
    final displayHour = hour == 0 ? 12 : (hour > 12 ? hour - 12 : hour);
    return '$displayHour:${minute.toString().padLeft(2, '0')} $period';
  }

  String? _routineMoodTimelineLine(Task task, DateTime day) {
    if (!task.repeatTask ||
        _isDailyJournalTask(task) ||
        !_isCompletedTask(task)) {
      return null;
    }
    final linkedInstructions = getTaskLinkedInstructions()
        .where((instruction) =>
            instruction.enabled && instruction.isLinkedToTask(task.task))
        .toList();
    if (linkedInstructions.isEmpty) {
      return '😐 ${task.task} steady at Neutral Mood';
    }

    final followed = linkedInstructions.where((instruction) {
      return instructionEntryForDate(instruction, day)?.followed ?? false;
    }).length;
    final ratio = followed / linkedInstructions.length;
    if (ratio >= 1) {
      return '🤩 ${task.task} reached Excellent Mood • all instructions followed';
    }
    if (ratio >= 0.75) {
      return '😄 ${task.task} recovered to Happy Mood • $followed/${linkedInstructions.length} instructions followed';
    }
    if (ratio >= 0.5) {
      return '🙂 ${task.task} reached Good Mood • $followed/${linkedInstructions.length} instructions followed';
    }
    if (followed > 0) {
      return '😐 ${task.task} stayed Neutral • $followed/${linkedInstructions.length} instructions followed';
    }
    return '😕 ${task.task} completed but skipped linked instructions';
  }

  int _streakBonusForLength(int streakLength) {
    const bonuses = {
      3: 10,
      7: 25,
      15: 50,
      30: 100,
      60: 200,
      100: 500,
    };
    return bonuses[streakLength] ?? 0;
  }

  int _routineCompletionStreakForDate(Task task, DateTime date) {
    if (!task.repeatTask || !_isCompletedTask(task)) return 0;
    final frequency = _normalizedRepeatFrequency(task.repeatFrequency);
    final stepDays = frequency == 'daily'
        ? 1
        : frequency == 'weekly'
            ? 7
            : 0;
    if (stepDays == 0) return 0;

    final completedOccurrences = <DateTime>{};
    for (final entry in getAllTasksByDate().entries) {
      for (final candidate in entry.value) {
        if (_isSameRecurringSeriesIdentity(candidate, task) &&
            _isCompletedTask(candidate)) {
          final occurrence = _currentOccurrenceDate(
              candidate.repeatFrequency, candidate.dueDate);
          completedOccurrences
              .add(DateTime(occurrence.year, occurrence.month, occurrence.day));
        }
      }
    }

    var cursor = _currentOccurrenceDate(task.repeatFrequency, date);
    cursor = DateTime(cursor.year, cursor.month, cursor.day);
    var streak = 0;
    while (completedOccurrences.contains(cursor)) {
      streak++;
      cursor = cursor.subtract(Duration(days: stepDays));
    }
    return streak;
  }

  String _autoJourneyId(DateTime date) {
    return '$_autoJourneyPrefix${_formatKey(date)}';
  }

  Future<void> _syncAutoJourneyForDate(DateTime date) async {
    final day = DateTime(date.year, date.month, date.day);
    final snapshot = calculateProductivitySnapshotForDate(day);
    final tasks = getTasksForDate(day);
    final journal = getJournalEntryForDate(day);
    final manualEntries = getAllJourneyEntries()
        .where((entry) =>
            !entry.isAutoDailySummary && _isSameDate(entry.date, day))
        .toList();
    final photoCount = manualEntries.where((entry) => entry.hasImage).length;
    final lifetime = getLifetimeProductivityStats();
    final lines = <String>[
      '${_isSameDate(day, DateTime.now()) ? 'Today' : 'Day'} • ${_humanDate(day)}',
    ];

    for (final task in tasks) {
      final status = task.status.trim().toLowerCase();
      final minutes = taskRecordedMinutesForDay(task);
      if (_isCompletedTask(task) && minutes > 0) {
        if (_isDailyJournalTask(task)) {
          lines.add(
              '📔 Daily Journal completed • Reflection saved successfully • +$minutes min');
        } else {
          lines.add(
            '${task.repeatTask ? '✅ Routine' : '✅ Task'} ${task.task} completed • +$minutes min',
          );
          final moodLine = _routineMoodTimelineLine(task, day);
          if (moodLine != null) lines.add(moodLine);
        }
      } else if (task.repeatTask &&
          !_isDailyJournalTask(task) &&
          (status == 'missed' ||
              status == 'overdue' ||
              status == 'cancelled')) {
        lines.add(
            "❌ ${task.task} ${status == 'cancelled' ? 'cancelled' : status}");
        lines.add('😞 ${task.task} missed today');
      }

      for (final phase in taskSteps(task).where((phase) => phase.isCompleted)) {
        lines.add(
            '🧩 ${task.task} phase completed: ${phase.name} • +${phase.minutes} min');
      }
    }

    final disabledRoutines = tasks
        .where((task) =>
            task.repeatTask &&
            !_isDailyJournalTask(task) &&
            !task.routineEnabled)
        .length;
    final enabledRoutines = tasks
        .where((task) =>
            task.repeatTask &&
            !_isDailyJournalTask(task) &&
            task.routineEnabled)
        .length;
    if (disabledRoutines > 0) {
      lines.add(
          '⏸️ $disabledRoutines routine${disabledRoutines == 1 ? '' : 's'} disabled');
    }
    if (enabledRoutines > 0) {
      lines.add(
          '🔁 $enabledRoutines routine${enabledRoutines == 1 ? '' : 's'} enabled');
    }

    lines.add(
        '📊 Productivity score: ${snapshot.productivityScore.toStringAsFixed(1)}%');
    lines.add('⭐ Points earned today: +${snapshot.totalPoints}');
    if (snapshot.streakBonusPoints > 0) {
      lines.add('🏆 Streak bonus earned: +${snapshot.streakBonusPoints}');
    }
    if (snapshot.timingBonusPoints > 0) {
      lines.add('⏰ Timing bonus earned: +${snapshot.timingBonusPoints}');
    }
    for (final event in snapshot.pointEvents.where((event) =>
        event.streakBonusPoints > 0 || event.timingBonusPoints > 0)) {
      if (event.streakBonusPoints > 0) {
        lines.add(
            '🔥 ${event.title} • ${event.reason} • +${event.streakBonusPoints} streak bonus points');
      }
      if (event.timingBonusPoints > 0) {
        lines.add(
            '⏰ ${event.title} • ${event.reason} • +${event.timingBonusPoints} timing bonus points • +${event.pointsBonus} Points');
      }
    }
    lines.add('💎 Lifetime points: ${lifetime.totalPoints}');
    lines.add(
        '🔥 Streak: ${lifetime.currentStreak} day${lifetime.currentStreak == 1 ? '' : 's'}');
    lines.add(
        '🏅 Lifetime Points: ${lifetime.points} • Level ${lifetime.level}');

    if (journal != null) {
      lines.add('😊 Mood: ${journal.mood}');
      if (journal.reflection.trim().isNotEmpty) {
        lines.add('📝 Reflection added');
      }
    }
    if (photoCount > 0) {
      lines.add('📷 $photoCount photo${photoCount == 1 ? '' : 's'} attached');
    }

    final hasTaskActivity = tasks
        .any((task) => !_isDailyJournalTask(task) || _isCompletedTask(task));
    final hasActivity = snapshot.totalPoints > 0 ||
        hasTaskActivity ||
        journal != null ||
        manualEntries.isNotEmpty;
    final key = _journeyKey(_autoJourneyId(day));
    if (!hasActivity) {
      await _box.delete(key);
      return;
    }

    final accent = tasks.isNotEmpty
        ? tasks.first.colorValue
        : journal != null
            ? _journalMoodColor(journal.mood)
            : 0xFF1E88E5;

    final entry = JourneyEntry(
      id: _autoJourneyId(day),
      date: day,
      type: 'Daily auto update',
      title: _isSameDate(day, DateTime.now())
          ? 'Today’s activity'
          : 'Daily activity',
      description: lines.join('\n'),
      colorValue: accent,
    );
    await _box.put(key, entry.toStorageList());
  }

  String _humanDate(DateTime date) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    return '${date.day} ${months[(date.month - 1).clamp(0, 11)]} ${date.year}';
  }

  int _journalMoodColor(String mood) {
    switch (mood.toLowerCase()) {
      case 'focused':
        return 0xFF26A69A;
      case 'happy':
        return 0xFFFFB74D;
      case 'calm':
        return 0xFF81C784;
      case 'stressed':
        return 0xFFFF8A65;
      case 'tired':
        return 0xFF9575CD;
      default:
        return 0xFF1E88E5;
    }
  }

  Map<String, int> getTaskSummaryForDate(DateTime date) {
    final tasks = getTasksForDate(date);
    final completed = tasks.where((task) => task.done).length;
    return {
      'completed': completed,
      'pending': tasks.length - completed,
    };
  }

  Map<DateTime, List<Task>> getAllTasksByDate() {
    final result = <DateTime, List<Task>>{};

    for (final key in _box.keys) {
      if (key is! String) continue;

      final parsedDate = DateTime.tryParse(key);
      if (parsedDate == null) continue;

      final tasks = _box.get(key);
      if (tasks == null) continue;

      final day = DateTime(parsedDate.year, parsedDate.month, parsedDate.day);
      result[day] = [
        ..._dedupeRecurringTasksForDate(
          tasks
              .cast<Task>()
              .where((task) => !_isDailyJournalTask(task))
              .toList(),
        ),
        _dailyJournalTaskForDate(day),
      ];
    }

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    result.putIfAbsent(today, () => <Task>[_dailyJournalTaskForDate(today)]);
    for (final journal in getAllJournalEntries()) {
      final day =
          DateTime(journal.date.year, journal.date.month, journal.date.day);
      result.putIfAbsent(day, () => <Task>[_dailyJournalTaskForDate(day)]);
    }

    return result;
  }

  List<MotivationMotto> getMotivationMottos() {
    final raw = (_box.get(_mottoListKey) ?? <Map<String, dynamic>>[]);
    return raw
        .whereType<Map>()
        .map(MotivationMotto.fromMap)
        .where((motto) => motto.quote.trim().isNotEmpty)
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  Future<void> saveMotivationMotto(MotivationMotto motto) async {
    final mottos = getMotivationMottos();
    final index = mottos.indexWhere((item) => item.id == motto.id);
    if (index >= 0) {
      mottos[index] = motto;
    } else {
      mottos.insert(0, motto);
    }
    await _saveMotivationMottos(mottos);
  }

  Future<void> deleteMotivationMotto(String id) async {
    final mottos = getMotivationMottos()..removeWhere((item) => item.id == id);
    await _saveMotivationMottos(mottos);
  }

  Future<void> setMotivationMottoFlag(String id,
      {bool? favorite, bool? pinned, bool? todaysMotto, bool? enabled}) async {
    final mottos = getMotivationMottos()
        .map((motto) => motto.copyWith(
              favorite: motto.id == id
                  ? (favorite ?? motto.favorite)
                  : motto.favorite,
              pinned: pinned == true
                  ? motto.id == id
                  : (motto.id == id ? (pinned ?? motto.pinned) : motto.pinned),
              todaysMotto: todaysMotto == true
                  ? motto.id == id
                  : (motto.id == id
                      ? (todaysMotto ?? motto.todaysMotto)
                      : motto.todaysMotto),
              enabled:
                  motto.id == id ? (enabled ?? motto.enabled) : motto.enabled,
            ))
        .toList();
    await _saveMotivationMottos(mottos);
  }

  MotivationMotto? getFeaturedMotivationMotto() {
    final active =
        getMotivationMottos().where((motto) => motto.enabled).toList();
    if (active.isEmpty) return null;
    for (final predicate in [
      (MotivationMotto motto) => motto.todaysMotto,
      (MotivationMotto motto) => motto.pinned,
      (MotivationMotto motto) => motto.favorite,
    ]) {
      final matches = active.where(predicate).toList();
      if (matches.isNotEmpty) return matches.first;
    }
    return active.first;
  }

  MotivationMotto? getNextMotivationMotto({String? excludeId}) {
    final active = getMotivationMottos()
        .where((motto) => motto.enabled && motto.id != excludeId)
        .toList();
    if (active.isEmpty) {
      final fallback =
          getMotivationMottos().where((motto) => motto.enabled).toList();
      return fallback.isEmpty ? null : fallback.first;
    }
    active.sort((a, b) {
      final shownCompare = (a.lastShownAt ??
              DateTime.fromMillisecondsSinceEpoch(0))
          .compareTo(b.lastShownAt ?? DateTime.fromMillisecondsSinceEpoch(0));
      if (shownCompare != 0) return shownCompare;
      return a.showCount.compareTo(b.showCount);
    });
    return active.first;
  }

  Future<void> markMotivationMottoShown(String id) async {
    final mottos = getMotivationMottos()
        .map((motto) => motto.id == id
            ? motto.copyWith(
                lastShownAt: DateTime.now(), showCount: motto.showCount + 1)
            : motto)
        .toList();
    await _saveMotivationMottos(mottos);
  }

  MottoReminderSettings getMottoReminderSettings() {
    final raw = _box.get(_mottoSettingsKey);
    if (raw is List && raw.isNotEmpty && raw.first is Map) {
      return MottoReminderSettings.fromMap(raw.first as Map);
    }
    return const MottoReminderSettings();
  }

  Future<void> saveMottoReminderSettings(MottoReminderSettings settings) async {
    await _box.put(_mottoSettingsKey, <Map<String, dynamic>>[settings.toMap()]);
  }

  Future<void> _saveMotivationMottos(List<MotivationMotto> mottos) async {
    await _box.put(
        _mottoListKey, mottos.map((motto) => motto.toMap()).toList());
  }

  /// Returns a ValueListenable that rebuilds when the box changes
  ValueListenable<Box<List>> getBoxListenable() {
    return _box.listenable();
  }

  /// Commit pending local writes before the operating system suspends the app.
  Future<void> flush() async {
    if (_box.isOpen) await _box.flush();
  }
}

class _RoutineSchedule {
  final int startMinutes;
  final int endMinutes;
  final int bonusPoints;

  const _RoutineSchedule({
    required this.startMinutes,
    required this.endMinutes,
    required this.bonusPoints,
  });
}

class _RoutineTimingBonus {
  final int points;
  final int xp;
  final String reason;

  const _RoutineTimingBonus(
      {required this.points, required this.xp, required this.reason});

  const _RoutineTimingBonus.none()
      : points = 0,
        xp = 0,
        reason = '';
}
