import 'dart:convert';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../models/instruction.dart';
import '../models/journal_entry.dart';
import '../models/journey_entry.dart';
import '../models/magic_focus_checkpoint.dart';
import '../models/motivation_motto.dart';
import '../models/productivity_snapshot.dart';
import '../models/reward_money.dart';
import '../models/task_model.dart';
import '../models/task_step.dart';
import '../utils/calendar_dates.dart';
import '../utils/entity_id.dart';
import '../models/user_profile.dart';
import '../constants/dashboard_themes.dart';
import 'durable_image_store.dart';
import 'hive_migration_backup.dart';
import 'hive_schema_migration.dart';
import 'local_recovery.dart';
import 'recovery_diagnostics.dart';
import 'productivity_calculator.dart';
import 'routine_schedule.dart';
import '../utils/task_time_utils.dart';

part 'local_web_focus.dart';
part 'local_web_tasks.dart';
part 'local_web_wellness.dart';

class HiveService {
  HiveService._privateConstructor({this.boxName = 'tasksBox'});

  @visibleForTesting
  HiveService.forTesting({required String boxName})
      : this._privateConstructor(boxName: boxName);

  static final HiveService instance = HiveService._privateConstructor();

  final String boxName;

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
  static const _journeyPrefix = '__journey__';
  static const _productivityPrefix = '__productivity_snapshot__';
  static const _instructionPrefix = '__instruction__';
  static const _rewardLedgerPrefix = '__reward_ledger__';
  static const _rewardGoalPrefix = '__reward_goal__';
  static const _mottoListKey = '__motivation_mottos__';
  static const _mottoSettingsKey = '__motivation_motto_settings__';
  static const _autoJourneyPrefix = 'auto_journey_';

  static const _magicFocusKey = '__meta_magic_focus__';
  static const _magicDraftKey = '__meta_magic_input__';
  static const _pendingTaskMoveKey = '__pending_task_move__';
  static const _dirtyProductivityPrefix = '__meta_dirty_productivity__';
  static String dirtyProductivityKey(String date) =>
      '$_dirtyProductivityPrefix$date';
  static const _pendingRewardFundingKey = '__meta_pending_reward_funding__';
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

  static final _occurrenceIdSuffix = RegExp(r':occ:\d{4}-\d{2}-\d{2}$');

  static const List<String> _defaultCategories = [
    'Work',
    'Personal',
    'Study',
    'Health',
    'Fitness',
    'Self-care',
    'Finance',
    _dailyJournalCategory,
  ];
  late Box<List> _box;
  bool _localStoreReady = false;
  Future<void> _taskWriteQueue = Future<void>.value();

  bool _transferring = false;

  /// Serialized changes queue behind the snapshot. Other writers must retry.
  /// Reads stay available to Flutter listeners throughout a transfer.
  Box<List> get _writable {
    if (_transferring) throw StateError('Backup or restore in progress.');
    return _box;
  }

  Future<T> withTransfer<T>(Future<T> Function(Box<List>) operation) =>
      _serializeTaskWrites(() async {
        if (!_localStoreReady || !_box.isOpen || _box.path == null) {
          throw StateError('Local storage is unavailable.');
        }
        _transferring = true;
        try {
          await _box.flush();
          return await operation(_box);
        } finally {
          _transferring = false;
        }
      });

  Future<void> init({String? storagePath}) async {
    _localStoreReady = false;
    if (!Hive.isAdapterRegistered(1)) {
      Hive.registerAdapter(TaskStepAdapter());
    }
    if (!Hive.isAdapterRegistered(0)) {
      Hive.registerAdapter(TaskAdapter());
    }

    if (storagePath != null) await guardNativeDatabase(storagePath, boxName);
    if (kIsWeb) await guardBrowserDatabase(boxName, currentHiveSchemaVersion);
    final Box<List> box;
    try {
      box = await openHiveWithoutCrashRecovery(boxName, path: storagePath);
    } on HiveError catch (_, stackTrace) {
      Error.throwWithStackTrace(
        const HiveMigrationException(
            'The database could not be read. Keep the database and its backups, close other Momentum windows, then use the storage recovery guide if retrying fails.'),
        stackTrace,
      );
    }
    _box = box;
    try {
      if (kIsWeb && box.isEmpty) {
        await guardBrowserDatabase(boxName, currentHiveSchemaVersion,
            activeIsEmpty: true);
      }
      try {
        await migrateHiveSchema(_box,
            recoverPendingTaskMove: _recoverPendingTaskMove);
      } on HiveMigrationException {
        rethrow;
      } catch (error, stackTrace) {
        if (isStorageFull(error)) rethrow;
        Error.throwWithStackTrace(
          const HiveMigrationException(
              'The database upgrade could not finish. Keep your app data, check available storage and retry. If it still fails, use the storage recovery guide.'),
          stackTrace,
        );
      }
      await _recoverPendingTaskMove();
      await _recoverRewardFunding();
      await _migrateAttachments();
      await refreshProductivitySnapshotsFromTasks(onlyMissing: true);
    } catch (_) {
      try {
        await box.close();
      } catch (error, stackTrace) {
        recordRecoveryFailure('startup.storage.close', error, stackTrace);
      }
      rethrow;
    }
    _localStoreReady = true;
  }

  Task _withNormalizedTaskName(Task task) {
    return task.copyWith(task: task.task.trim(), steps: taskSteps(task));
  }

  List<Task> _dedupeRecurringTasksForDate(Iterable<Task> tasks) {
    final result = <Task>[];
    final recurringIndex = <String, int>{};

    for (final task in tasks) {
      if (!task.repeatTask || task.recurringSeriesId == null) {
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
    return '${task.recurringSeriesKey}|${_formatKey(due)}';
  }

  Iterable<String> get _taskDateKeys => hiveTaskBucketKeys(_box);

  String _formatKey(DateTime date) {
    final text = date.toIso8601String();
    return text.substring(0, text.indexOf('T'));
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

  Task _withStoredCalendarDate(Task task, DateTime day) {
    final due = task.dueDate;
    if (due.year == day.year && due.month == day.month && due.day == day.day) {
      return task;
    }
    // Hive decodes local timestamps in the current time zone. The bucket key
    // still records the civil date the task was scheduled for.
    final createDate = due.isUtc ? DateTime.utc : DateTime.new;
    return task.copyWith(
      dueDate: createDate(day.year, day.month, day.day, due.hour, due.minute,
          due.second, due.millisecond, due.microsecond),
    );
  }

  ({String taskId, Set<String> sourceKeys})? _visibleTaskMove() {
    final intent = _box.get(_pendingTaskMoveKey);
    if (intent == null) return null;
    final targetKey = intent[1] as String;
    final taskId = (intent[2] as Task).id;
    // The move keeps its source on disk until the destination is durable.
    // As soon as the destination is visible, readers use that copy.
    if (!(_box.get(targetKey) ?? [])
        .cast<Task>()
        .any((task) => task.id == taskId)) {
      return null;
    }
    final sources = intent.length > 3
        ? (intent[3] as List).cast<String>()
        : [intent[0] as String];
    return (taskId: taskId, sourceKeys: sources.toSet()..remove(targetKey));
  }

  List<Task> getTasksForDate(DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    final move = _visibleTaskMove();
    final hiddenId = move != null && move.sourceKeys.contains(_formatKey(day))
        ? move.taskId
        : null;
    return [
      ..._storedTasksForDate(day)
          .where((task) => task.id != hiddenId)
          .map((task) => _withStoredCalendarDate(task, day)),
      _dailyJournalTaskForDate(day),
    ];
  }

  /// Returns the Master Tasks occurrences applicable to [date]. Existing
  /// occurrence records win over recurring templates, so completion state and
  /// completion timestamps remain the same records used by every dashboard.
  List<Task> getMasterTaskOccurrencesForDate(
    DateTime date, {
    bool includeDisabled = false,
    Map<DateTime, List<Task>>? taskHistory,
  }) {
    final day = DateTime(date.year, date.month, date.day);
    final allTasks = taskHistory ?? getAllTasksByDate();
    final exact = allTasks[day] ?? const <Task>[];
    final result = <Task>[];
    final recurringKeys = <String>{};
    final nonRoutineKeys = <String>{};
    final seriesStarts = <String, DateTime>{};
    for (final entry in allTasks.entries) {
      for (final task in entry.value.where((task) => task.repeatTask)) {
        final seriesKey = task.recurringSeriesKey;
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
      if (task.repeatTask) recurringKeys.add(task.recurringSeriesKey);
      if (!task.repeatTask) nonRoutineKeys.add(_nonRoutineTaskKey(task));
    }

    // An unfinished non-routine task remains actionable after its due date.
    // It is still the original Master Task object, not a generated copy.
    for (final entry in allTasks.entries) {
      for (final task in entry.value) {
        if (task.repeatTask || _isDailyJournalTask(task)) continue;
        final status = task.status.trim().toLowerCase();
        if (isTaskCompletedForTimeTracking(task) || status == 'cancelled') {
          continue;
        }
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
        final seriesKey = template.recurringSeriesKey;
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
          id: _recurringOccurrenceId(template, _formatKey(day)),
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

  String _nonRoutineTaskKey(Task task) => task.id;

  bool _recurrenceAppliesOn(Task task, DateTime start, DateTime day) {
    if (day.isBefore(start)) return false;
    switch (_normalizedRepeatFrequency(task.repeatFrequency)) {
      case 'daily':
        return true;
      case 'weekly':
        return day.weekday == start.weekday;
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
    final occurrence = source.repeatTask
        ? (index >= 0
            ? tasks[index]
            : source.copyWith(
                newOccurrence: true,
                id: _isSameDate(sourceDay, day)
                    ? source.id
                    : _recurringOccurrenceId(source, key),
              ))
        : index >= 0
            ? tasks[index]
            : findStoredTask(source.id);
    if (occurrence == null) throw StateError('Task no longer exists');
    if (source.repeatTask &&
        index < 0 &&
        !_taskDateKeys.any((key) => _box
            .get(key)!
            .cast<Task>()
            .any((task) => _isSameRecurringSeriesIdentity(task, source)))) {
      throw StateError('Routine no longer exists');
    }
    final status = completed ? 'Completed' : 'In Progress';
    if (index >= 0 &&
        occurrence.done == completed &&
        occurrence.status.trim().toLowerCase() == status.toLowerCase()) {
      if (completed) await _handleRecurringIfNeeded(updated: occurrence);
      return;
    }
    final now = DateTime.now();
    final updated = _withNormalizedTaskName(occurrence.copyWith(
      done: completed,
      status: status,
      dueDate: completed
          ? DateTime(
              day.year, day.month, day.day, now.hour, now.minute, now.second)
          : day,
    ));
    if (!source.repeatTask && index < 0) {
      if (!await _updateTaskByReference(occurrence, updated)) {
        throw StateError('Task no longer exists');
      }
      return;
    }
    if (index >= 0) {
      tasks[index] = updated;
    } else {
      tasks.add(updated);
    }
    await _writeTaskBuckets({key: tasks});
    await recalculateProductivitySnapshotForDate(day);
    if (completed) await _handleRecurringIfNeeded(updated: updated);
  }

  Task? findStoredTask(String id) {
    final move = _visibleTaskMove();
    for (final key in _taskDateKeys) {
      if (move != null && move.taskId == id && move.sourceKeys.contains(key)) {
        continue;
      }
      for (final task in _box.get(key)!.cast<Task>()) {
        if (task.id == id) {
          return _withStoredCalendarDate(task, DateTime.parse(key));
        }
      }
    }
    return null;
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
      recurringSeriesId: 'daily-journal',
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

  Future<void> _writeTaskBuckets(
    Map<String, List<Task>> buckets, {
    bool dedupeRecurring = true,
  }) async {
    final writes = <String, List>{};
    final storedBuckets = <String, List<Task>>{};
    for (final entry in buckets.entries) {
      final filtered =
          entry.value.where((task) => !_isDailyJournalTask(task)).toList();
      final stored =
          dedupeRecurring ? _dedupeRecurringTasksForDate(filtered) : filtered;
      storedBuckets[entry.key] = stored;
      writes[entry.key] = stored;
      writes[dirtyProductivityKey(entry.key)] = const [];
    }
    final affectedDates = _affectedRoutineStreakDates(storedBuckets);
    for (final date in affectedDates) {
      writes[dirtyProductivityKey(date)] = const [];
    }
    await _writable.putAll(writes);
    if (affectedDates.isNotEmpty) {
      await refreshProductivitySnapshotsFromTasks(onlyMissing: true);
    }
  }

  Set<String> _affectedRoutineStreakDates(Map<String, List<Task>> buckets) {
    Set<(String, String)> completedSeries(Iterable<Task> tasks) => {
          for (final task in tasks)
            if (task.repeatTask &&
                isTaskCompletedForTimeTracking(task) &&
                const {'daily', 'weekly'}
                    .contains(task.normalizedRepeatFrequency))
              (task.recurringSeriesKey, task.normalizedRepeatFrequency),
        };

    // Membership changes can shift a milestone across every later completed
    // occurrence. Persist those dirty dates with the task mutation for recovery.
    final firstChangedOccurrence = <String, DateTime>{};
    for (final entry in buckets.entries) {
      final previous =
          completedSeries((_box.get(entry.key) ?? const []).whereType<Task>());
      final current = completedSeries(entry.value);
      final changed =
          previous.difference(current).union(current.difference(previous));
      for (final (series, frequency) in changed) {
        final occurrence =
            _currentOccurrenceDate(frequency, DateTime.parse(entry.key));
        final first = firstChangedOccurrence[series];
        if (first == null || occurrence.isBefore(first)) {
          firstChangedOccurrence[series] = occurrence;
        }
      }
    }
    if (firstChangedOccurrence.isEmpty) return {};

    final affected = <String>{};
    for (final key in _taskDateKeys) {
      if (buckets.containsKey(key)) continue;
      final day = DateTime.parse(key);
      if (completedSeries(_box.get(key)!.cast<Task>()).any((entry) {
        final (series, frequency) = entry;
        final first = firstChangedOccurrence[series];
        return first != null &&
            !_currentOccurrenceDate(frequency, day).isBefore(first);
      })) {
        affected.add(key);
      }
    }
    return affected;
  }

  List<String> getCategories() {
    final saved = (_box.get(hiveCategoriesKey) ?? <String>[]).cast<String>();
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
        (_box.get(hiveCategoriesKey) ?? <String>[]).cast<String>().toList();
    if (!saved.any((item) => item.toLowerCase() == trimmed.toLowerCase()) &&
        !_defaultCategories
            .any((item) => item.toLowerCase() == trimmed.toLowerCase())) {
      saved.add(trimmed);
      await _writable.put(hiveCategoriesKey, saved);
    }
  }

  String getUsername() => getUserProfile().displayName;

  Future<String> persistPickedImage(String path) async {
    final boxPath = _box.path;
    if (boxPath == null) return path;
    return DurableImageStore(boxPath).persistPickedImage(path);
  }

  int _unavailableAttachmentCount = 0;
  int get unavailableAttachmentCount => _unavailableAttachmentCount;

  Future<void> _migrateAttachments() async {
    _unavailableAttachmentCount = 0;
    final boxPath = _box.path;
    if (boxPath == null) return;

    final images = DurableImageStore(boxPath);
    final updates = <String, List<dynamic>>{};
    final rawProfile = _box.get(_userProfileKey);
    if (rawProfile != null) {
      final recovered = await images.recoverProfile(rawProfile);
      if (recovered != null) updates[_userProfileKey] = recovered;
    }

    for (final key in _box.keys.whereType<String>()) {
      final reward = key.startsWith(_rewardGoalPrefix);
      if (reward || key.startsWith(_instructionPrefix)) {
        final raw = _box.get(key);
        if (raw == null) continue;
        final recovered = reward
            ? await images.recoverGoal(raw)
            : await images.recoverInstruction(raw);
        if (recovered != null) updates[key] = recovered;
        continue;
      }
      if (!key.startsWith(_journeyPrefix)) continue;
      final raw = _box.get(key);
      if (raw == null || raw.length <= 7 || raw[7] is! String) continue;
      final oldPath = raw[7] as String;
      final newPath = await images.recoverLegacyPath(oldPath);
      if (newPath != oldPath) {
        updates[key] = List<dynamic>.of(raw)..[7] = newPath;
      }
    }

    _unavailableAttachmentCount = images.unavailableCount;
    if (updates.isEmpty) return;
    await backupBeforeAttachmentMigration(_box);
    await _writable.putAll(updates);
    await _box.flush();
  }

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

  Future<void> saveUserProfile(UserProfile profile) =>
      _serializeTaskWrites(() => _saveUserProfile(profile));

  Future<void> _saveUserProfile(UserProfile profile) async {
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
    await _writable.put(_userProfileKey, trimmed.toStorageList());
    await _writable.put(_usernameKey, <String>[trimmed.displayName]);
    await _writable.put(_dashboardThemeKey,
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
    await _saveJourneyEntry(entry);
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
      _writable.put('__draft_journal_${_formatKey(date)}', [
        {'text': text, 'mood': mood}
      ]);

  Future<void> clearJournalDraft(DateTime date) =>
      _writable.delete('__draft_journal_${_formatKey(date)}');

  int getStartScreen() {
    final value = _box.get('__start_screen__');
    final index = value == null || value.isEmpty ? 0 : value.first;
    return index is int && index >= 0 && index < 4 ? index : 0;
  }

  Future<void> setStartScreen(int index) =>
      _writable.put('__start_screen__', [index.clamp(0, 3)]);

  JournalEntry? getJournalEntryForDate(DateTime date) {
    final raw = _box.get(_journalKey(date));
    if (raw == null) return null;
    return JournalEntry.fromStorageList(
        raw.cast<dynamic>(), DateTime(date.year, date.month, date.day));
  }

  Future<void> saveJournalEntry(JournalEntry entry) =>
      _serializeTaskWrites(() => _saveJournalEntry(entry));

  Future<void> _saveJournalEntry(JournalEntry entry) async {
    final day = DateTime(entry.date.year, entry.date.month, entry.date.day);
    await _writable.putAll({
      _journalKey(day): entry.toStorageList(),
      dirtyProductivityKey(_formatKey(day)): const [],
    });
    await recalculateProductivitySnapshotForDate(day);
  }

  Future<void> deleteJournalEntry(DateTime date) =>
      _serializeTaskWrites(() => _deleteJournalEntry(date));

  Future<void> _deleteJournalEntry(DateTime date) async {
    final day = DateTime(date.year, date.month, date.day);
    await _writable.put(dirtyProductivityKey(_formatKey(day)), const []);
    await _writable.delete(_journalKey(day));
    await recalculateProductivitySnapshotForDate(day);
  }

  Iterable<JournalEntry> _journalEntries() sync* {
    for (final key in _box.keys) {
      if (key is! String || !key.startsWith(_journalPrefix)) continue;
      final dateText = key.substring(_journalPrefix.length);
      final parsedDate = DateTime.tryParse(dateText);
      final raw = _box.get(key);
      if (parsedDate == null || raw == null) continue;
      yield JournalEntry.fromStorageList(raw.cast<dynamic>(), parsedDate);
    }
  }

  List<JournalEntry> getAllJournalEntries() =>
      _journalEntries().toList()..sort((a, b) => b.date.compareTo(a.date));

  String _journeyKey(String id) {
    return '$_journeyPrefix$id';
  }

  Future<void> saveJourneyEntry(JourneyEntry entry) =>
      _serializeTaskWrites(() => _saveJourneyEntry(entry));

  Future<void> _saveJourneyEntry(JourneyEntry entry) async {
    await _writable.put(_journeyKey(entry.id), entry.toStorageList());
    if (!entry.isAutoDailySummary) {
      await _syncAutoJourneyForDate(entry.date);
    }
  }

  Future<void> deleteJourneyEntry(String id) =>
      _serializeTaskWrites(() => _deleteJourneyEntry(id));

  Future<void> _deleteJourneyEntry(String id) async {
    final key = _journeyKey(id);
    final raw = _box.get(key);
    final entry = raw == null
        ? null
        : JourneyEntry.fromStorageList(raw.cast<dynamic>(), DateTime.now());
    await _writable.delete(key);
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
    return dashboardThemeTypeFromStorage(
        _getStringPreference(_dashboardThemeKey));
  }

  Future<void> setDashboardTheme(DashboardThemeType theme) async {
    await _writable.put(_dashboardThemeKey, <String>[theme.storageKey]);
  }

  DashboardPaletteType getDashboardPalette() {
    return dashboardPaletteTypeFromStorage(
        _getStringPreference(_dashboardPaletteKey));
  }

  Future<void> setDashboardPalette(DashboardPaletteType palette) async {
    await _writable.put(_dashboardPaletteKey, <String>[palette.storageKey]);
  }

  AppFontFamily getAppFontFamily() {
    return appFontFamilyFromStorage(_getStringPreference(_appFontFamilyKey));
  }

  Future<void> setAppFontFamily(AppFontFamily font) async {
    await _writable.put(_appFontFamilyKey, <String>[font.storageKey]);
  }

  AppFontScale getAppFontScale() {
    return appFontScaleFromStorage(_getStringPreference(_appFontScaleKey));
  }

  Future<void> setAppFontScale(AppFontScale scale) async {
    await _writable.put(_appFontScaleKey, <String>[scale.storageKey]);
  }

  AppFontWeightChoice getAppFontWeight() {
    return appFontWeightFromStorage(_getStringPreference(_appFontWeightKey));
  }

  Future<void> setAppFontWeight(AppFontWeightChoice weight) async {
    await _writable.put(_appFontWeightKey, <String>[weight.storageKey]);
  }

  DashboardLayoutStyle getDashboardLayoutStyle() {
    return dashboardLayoutStyleFromStorage(
        _getStringPreference(_dashboardLayoutStyleKey));
  }

  Future<void> setDashboardLayoutStyle(DashboardLayoutStyle layout) async {
    await _writable.put(_dashboardLayoutStyleKey, <String>[layout.storageKey]);
  }

  DashboardCardAnimationStyle getDashboardCardAnimationStyle() {
    return dashboardCardAnimationStyleFromStorage(
        _getStringPreference(_dashboardCardAnimationKey));
  }

  Future<void> setDashboardCardAnimationStyle(
      DashboardCardAnimationStyle animation) async {
    await _writable.put(_dashboardCardAnimationKey, <String>[animation.storageKey]);
  }

  DashboardAnimationSpeed getDashboardAnimationSpeed() {
    return dashboardAnimationSpeedFromStorage(
        _getStringPreference(_dashboardAnimationSpeedKey));
  }

  Future<void> setDashboardAnimationSpeed(DashboardAnimationSpeed speed) async {
    await _writable.put(_dashboardAnimationSpeedKey, <String>[speed.storageKey]);
  }

  DashboardChartStyle getDashboardChartStyle() {
    return dashboardChartStyleFromStorage(
        _getStringPreference(_dashboardChartStyleKey));
  }

  Future<void> setDashboardChartStyle(DashboardChartStyle chartStyle) async {
    await _writable.put(_dashboardChartStyleKey, <String>[chartStyle.storageKey]);
  }

  DashboardIconPack getDashboardIconPack() {
    return dashboardIconPackFromStorage(
        _getStringPreference(_dashboardIconPackKey));
  }

  Future<void> setDashboardIconPack(DashboardIconPack iconPack) async {
    await _writable.put(_dashboardIconPackKey, <String>[iconPack.storageKey]);
  }

  String? _getStringPreference(String key) {
    final Object? stored = _box.get(key)?.firstOrNull;
    return stored is String ? stored : null;
  }

  bool _getBoolPreference(String key) {
    final stored = _box.get(key);
    if (stored == null || stored.isEmpty) return false;
    return stored.first == true;
  }

  bool getFollowSystemTheme() => _getBoolPreference(_followSystemThemeKey);

  Future<void> setFollowSystemTheme(bool value) async {
    await _writable.put(_followSystemThemeKey, <dynamic>[value]);
  }

  bool getAutoDayNight() => _getBoolPreference(_autoDayNightKey);

  Future<void> setAutoDayNight(bool value) async {
    await _writable.put(_autoDayNightKey, <dynamic>[value]);
  }

  bool getAdaptiveColors() => _getBoolPreference(_adaptiveColorsKey);

  Future<void> setAdaptiveColors(bool value) async {
    await _writable.put(_adaptiveColorsKey, <dynamic>[value]);
  }

  List<String> getDelegates() {
    return (_box.get(hiveDelegatesKey) ?? <String>[]).cast<String>().toList();
  }

  Future<void> addDelegate(String delegate) async {
    final trimmed = delegate.trim();
    if (trimmed.isEmpty) return;

    final saved =
        (_box.get(hiveDelegatesKey) ?? <String>[]).cast<String>().toList();
    if (!saved.any((item) => item.toLowerCase() == trimmed.toLowerCase())) {
      saved.add(trimmed);
      await _writable.put(hiveDelegatesKey, saved);
    }
  }

  Future<void> addTask(DateTime date, Task task) =>
      _serializeTaskWrites(() => _addTask(date, task));

  Future<void> _addTask(DateTime date, Task task) async {
    final key = _formatKey(date);
    final tasks = _storedTasksForDate(date);
    var normalizedTask = _withNormalizedTaskName(task);
    final index =
        tasks.indexWhere((existing) => existing.id == normalizedTask.id);
    if (index >= 0) {
      normalizedTask = normalizedTask.copyWith(
          recurringSeriesId: tasks[index].recurringSeriesId);
      tasks[index] = normalizedTask;
    } else {
      tasks.add(normalizedTask);
    }
    await _writeTaskBuckets({key: tasks});
    await recalculateProductivitySnapshotForDate(date);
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
    await _writeTaskBuckets({key: tasks});
    await recalculateProductivitySnapshotForDate(date);

    await _handleRecurringIfNeeded(updated: normalizedTask);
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

    final nextOccurrence = updated.copyWith(
      newOccurrence: true,
      id: _recurringOccurrenceId(updated, nextKey),
      dueDate: nextDueDate,
      done: false,
      status: 'Not Updated',
    );

    final existingIndex = nextDateTasks.indexWhere(
      (task) => _isSameRecurringTaskIdentity(task, nextOccurrence),
    );

    if (existingIndex >= 0) return;
    nextDateTasks.add(nextOccurrence);

    await _writeTaskBuckets({nextKey: nextDateTasks});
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
        return DateTime(dueDate.year, dueDate.month, dueDate.day + 1);
      case 'weekly':
        return DateTime(dueDate.year, dueDate.month, dueDate.day + 7);
      case 'monthly':
        var month = dueDate.month + 1;
        while (DateTime(dueDate.year, month, dueDate.day).day != dueDate.day) {
          month++;
        }
        return DateTime(dueDate.year, month, dueDate.day);
      case 'yearly':
        var year = dueDate.year + 1;
        while (DateTime(year, dueDate.month, dueDate.day).day != dueDate.day) {
          year++;
        }
        return DateTime(year, dueDate.month, dueDate.day);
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
        return DateTime(day.year, day.month, day.day - day.weekday + 1);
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
      dueDate: isTaskCompletedForTimeTracking(normalizedTask)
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

    await _writeTaskBuckets({key: tasks});
    await recalculateProductivitySnapshotForDate(occurrenceDate);
    await _handleRecurringIfNeeded(updated: normalizedUpdated);
    return true;
  }

  Future<void> saveTaskChanges(Task original, Task updated) async {
    final saved = original.repeatTask
        ? await updateRecurringTaskSeriesByReference(original, updated)
        : await updateTaskByReference(original, updated);
    if (!saved) throw StaleTaskReference();
  }

  /// Read and update the latest record together for a partial task edit.
  Future<void> mutateTaskByReference(Task original, Task Function(Task) edit) =>
      _serializeTaskWrites(() async {
        final current = findStoredTask(original.id);
        if (current != null) {
          final updated = edit(current);
          if (identical(updated, current)) return;
          final saved = current.repeatTask
              ? await _updateRecurringTaskSeriesByReference(current, updated)
              : await _updateTaskByReference(current, updated);
          if (saved) return;
        }
        throw StaleTaskReference();
      });

  MagicFocusCheckpoint? get magicFocusCheckpoint {
    final saved = _box.get(_magicFocusKey)?.firstOrNull;
    return saved is Map ? MagicFocusCheckpoint.fromMap(saved) : null;
  }

  ({String tool, String title, String input, String background})?
      magicInputDraft(String scope) {
    final draft = _box.get(_magicDraftKey);
    if (draft == null ||
        draft.length != 5 ||
        draft[0] != scope ||
        draft.any((value) => value is! String)) {
      return null;
    }
    return (
      tool: draft[1] as String,
      title: draft[2] as String,
      input: draft[3] as String,
      background: draft[4] as String,
    );
  }

  Future<void> saveMagicInputDraft(
    String scope, {
    required String tool,
    required String title,
    required String input,
    required String background,
  }) =>
      _serializeTaskWrites(() async {
        await _writable.put(_magicDraftKey, [scope, tool, title, input, background]);
        await _box.flush();
      });

  Future<void> clearMagicInputDraft(String scope) =>
      _serializeTaskWrites(() async {
        if (_box.get(_magicDraftKey)?.firstOrNull == scope) {
          await _writable.delete(_magicDraftKey);
        }
      });

  /// Compare session identity so a delayed timer write cannot replace a newer session.
  Future<void> saveMagicFocus(
    MagicFocusCheckpoint? checkpoint, {
    required String? expectedSessionId,
  }) =>
      _serializeTaskWrites(() async {
        if (magicFocusCheckpoint?.sessionId != expectedSessionId) {
          throw FocusSessionChanged();
        }
        if (checkpoint == null) {
          await _writable.delete(_magicFocusKey);
        } else {
          await _writable.put(_magicFocusKey, [checkpoint.toMap()]);
        }
      });

  Future<void> setTaskStepCompleted(
    Task task,
    String stepId,
    bool completed, {
    int? actualMinutes,
    TaskStep? expectedStep,
  }) =>
      mutateTaskByReference(task, (current) {
        final now = DateTime.now();
        final todayEnd = DateTime(now.year, now.month, now.day + 1);
        if (current.repeatTask ||
            _isDailyJournalTask(current) ||
            current.status.trim().toLowerCase() == 'cancelled' ||
            !current.dueDate.isBefore(todayEnd)) {
          throw StaleTaskReference();
        }
        final steps = taskSteps(current).toList();
        final index = steps.indexWhere((step) => step.id == stepId);
        if (index < 0 ||
            steps[index].isCancelled ||
            steps.any((step) => step.parentId == stepId)) {
          throw StaleTaskReference();
        }
        final step = steps[index];
        if (step.isCompleted == completed) return current;
        if (expectedStep != null &&
            !mapEquals(step.toMap(), expectedStep.toMap())) {
          throw StaleTaskReference();
        }
        steps[index] = completed
            ? step.copyWith(
                status: 'Completed',
                completedAt: now,
                actualMinutes: actualMinutes ?? step.minutes,
              )
            : step.copyWith(status: 'Not Started', clearCompletion: true);
        return current.copyWith(
          steps: steps,
          status: completed && current.status == 'Not Started'
              ? 'In Progress'
              : null,
        );
      });

  Future<bool> updateTaskByReference(Task original, Task updated) =>
      _serializeTaskWrites(() => _updateTaskByReference(original, updated));

  Future<bool> _updateTaskByReference(Task original, Task updated) async {
    final normalizedUpdated = _withNormalizedTaskName(updated);

    for (final key in _box.keys) {
      if (key is! String) continue;
      final changedDate = parseHiveTaskBucket(key);
      if (changedDate == null) continue;

      final rawList = _box.get(key);
      if (rawList == null) continue;
      final tasks = rawList.cast<Task>();

      for (int i = 0; i < tasks.length; i++) {
        final candidate = tasks[i];
        if (identical(candidate, original) ||
            _matchesTaskIdentity(candidate, original)) {
          if (_formatKey(normalizedUpdated.dueDate) != key) {
            final moved = normalizedUpdated.copyWith(
                id: candidate.id, legacyCloudId: candidate.legacyCloudId);
            await _recordTaskMove([key], moved);
            return true;
          }
          final updatedTasks = tasks.toList();
          updatedTasks[i] = normalizedUpdated.copyWith(
              id: candidate.id, legacyCloudId: candidate.legacyCloudId);
          await _writeTaskBuckets({key: updatedTasks});
          await recalculateProductivitySnapshotForDate(changedDate);
          await _handleRecurringIfNeeded(updated: updatedTasks[i]);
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
    await _writable.put(_pendingTaskMoveKey,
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
    final sourceBuckets = {
      for (final key in sources.where((key) => key != targetKey))
        key: (_box.get(key) ?? [])
            .cast<Task>()
            .where((task) => task.id != updated.id)
            .toList(),
    };
    final affectedDates =
        _affectedRoutineStreakDates({targetKey: destination, ...sourceBuckets});
    final writes = <String, List>{
      targetKey: destination,
      for (final date in affectedDates) dirtyProductivityKey(date): const [],
    };
    await _writable.putAll(writes);
    await _box.flush();
    for (final entry in sourceBuckets.entries) {
      await _writable.put(entry.key, entry.value);
    }
    await _box.flush();
    for (final key in {...sources, targetKey}) {
      await recalculateProductivitySnapshotForDate(DateTime.parse(key));
    }
    if (_box.keys
        .whereType<String>()
        .any((key) => key.startsWith(_dirtyProductivityPrefix))) {
      await refreshProductivitySnapshotsFromTasks(onlyMissing: true);
    }
    await _writable.delete(_pendingTaskMoveKey);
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
          await _writeTaskBuckets({key: tasks});
          final changedDate = DateTime.parse(key);
          await recalculateProductivitySnapshotForDate(changedDate);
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
    Task original,
    Task updated, {
    Task Function(Task)? patchOccurrence,
  }) async {
    if (!original.repeatTask || !updated.repeatTask) return false;

    final normalizedUpdated =
        _withNormalizedTaskName(updated.copyWith(repeatTask: true));
    final buckets = <String, List<Task>>{};
    final enabledChanged =
        normalizedUpdated.routineEnabled != original.routineEnabled;

    for (final key in _box.keys) {
      if (key is! String || DateTime.tryParse(key) == null) continue;

      final rawList = _box.get(key);
      if (rawList == null) continue;
      final tasks = rawList.cast<Task>().toList();
      var listChanged = false;

      for (int i = 0; i < tasks.length; i++) {
        final candidate = tasks[i];
        if (_isSameRecurringSeriesIdentity(candidate, original)) {
          // Partial editors only own the fields they display. Preserve the
          // other metadata of each individual occurrence, including its ID.
          tasks[i] = patchOccurrence?.call(candidate) ??
              _withOccurrenceIdentity(normalizedUpdated, candidate).copyWith(
                dueDate: candidate.dueDate,
                done: candidate.done,
                status: candidate.status,
                hourSlot: candidate.hourSlot,
                routineEnabled: enabledChanged
                    ? normalizedUpdated.routineEnabled
                    : candidate.routineEnabled,
              );
          listChanged = true;
        }
      }

      if (listChanged) {
        buckets[key] = tasks;
      }
    }

    if (buckets.isEmpty) return false;
    await _writeTaskBuckets(buckets);
    for (final key in buckets.keys) {
      await recalculateProductivitySnapshotForDate(DateTime.parse(key));
    }

    if (enabledChanged && normalizedUpdated.routineEnabled) {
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
          listChanged = true;
        }
      }

      if (listChanged) {
        buckets[key] = tasks;
      }
    }

    if (buckets.isEmpty) return false;
    await _writeTaskBuckets(buckets);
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

    await _writeTaskBuckets({key: tasks});
    await recalculateProductivitySnapshotForDate(occurrenceDate);
  }

  bool _matchesTaskIdentity(Task a, Task b) {
    return a.id == b.id;
  }

  String _recurringOccurrenceId(Task template, String day) =>
      '${template.id.replaceFirst(_occurrenceIdSuffix, '')}:occ:$day';

  Task _withOccurrenceIdentity(Task task, Task? existing) => task.copyWith(
        newOccurrence: true,
        id: existing?.id ??
            _recurringOccurrenceId(task, _formatKey(task.dueDate)),
        recurringSeriesId:
            existing?.recurringSeriesId ?? task.recurringSeriesId,
        legacyCloudId: existing?.legacyCloudId,
      );

  bool _isSameRecurringSeriesIdentity(Task a, Task b) {
    return a.repeatTask &&
        b.repeatTask &&
        a.recurringSeriesKey == b.recurringSeriesKey;
  }

  bool _isSameRecurringTaskIdentity(Task a, Task b) {
    return _isSameRecurringSeriesIdentity(a, b) &&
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

  Future<void> saveInstruction(InstructionRule instruction) =>
      _serializeTaskWrites(() {
        final saved = _storedInstruction(instruction.id);
        return _saveInstruction(instruction.copyWith(history: saved?.history));
      });

  InstructionRule? _storedInstruction(String id) {
    final raw = _box.get(_instructionKey(id));
    return raw == null ? null : InstructionRule.fromStorageList(raw);
  }

  Future<void> _saveInstruction(InstructionRule instruction,
      {DateTime? affectedDate}) async {
    final stored = instruction.toStorageList();
    final boxPath = _box.path;
    final recovered = boxPath == null
        ? null
        : await DurableImageStore(boxPath).recoverInstruction(stored);
    await _writable.putAll({
      _instructionKey(instruction.id): recovered ?? stored,
      if (affectedDate != null)
        dirtyProductivityKey(_formatKey(affectedDate)): const [],
    });
  }

  Future<void> deleteInstruction(String id) => _serializeTaskWrites(() async {
        final instruction = _storedInstruction(id);
        if (instruction == null) return;
        await _saveInstruction(
            instruction.copyWith(archived: true, enabled: false));
      });

  Future<void> setInstructionEnabled(
          InstructionRule instruction, bool enabled) =>
      _serializeTaskWrites(() async {
        final saved = _storedInstruction(instruction.id);
        if (saved == null || saved.archived) return;
        await _saveInstruction(saved.copyWith(enabled: enabled));
      });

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
          List<InstructionOption> options = const []}) =>
      _serializeTaskWrites(() async {
        final saved = _storedInstruction(instruction.id) ?? instruction;
        if (saved.archived || !saved.enabled) return;
        await _updateInstructionStatus(saved, date, status,
            note: note, level: level, option: option, options: options);
      });

  Future<void> _updateInstructionStatus(
      InstructionRule instruction, DateTime date, String status,
      {required String note,
      required InstructionLevel? level,
      required InstructionOption? option,
      required List<InstructionOption> options}) async {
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
    await _saveInstruction(instruction.copyWith(history: updatedHistory),
        affectedDate: occurrence);
    await recalculateProductivitySnapshotForDate(occurrence);
  }

  DateTime _instructionOccurrenceDate(
      InstructionRule instruction, DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    switch (instruction.repeatType.trim().toLowerCase()) {
      case 'weekly':
        return startOfCalendarWeek(day);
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
        return addCalendarDays(occurrence, -1);
      case 'weekly':
        return addCalendarDays(occurrence, -7);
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
    if (instructionEntryForDate(instruction, date)?.missed == true) return 0;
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

  Future<void> saveRewardGoal(RewardGoal goal) =>
      _serializeTaskWrites(() async {
        await _recoverRewardFunding();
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
        await _writable.put(_rewardGoalKey(updated.id), updated.toStorageList());
      });

  Future<void> deleteRewardGoal(String id) => _serializeTaskWrites(() async {
        await _recoverRewardFunding();
        await _writable.delete(_rewardGoalKey(id));
      });

  RewardGoal _normalizeRewardGoal(RewardGoal goal) {
    if (goal.targetAmountRupees > 0 &&
        goal.savedAmountRupees >= goal.targetAmountRupees) {
      return goal.copyWith(
          status: RewardGoal.statusAchieved,
          completedAt: goal.completedAt ?? DateTime.now());
    }
    return goal;
  }

  /// Reuse [operationId] only when retrying the same ledger write.
  Future<void> withdrawRewardMoney({
    required int amountRupees,
    required String reason,
    String goalId = '',
    String goalName = '',
    String note = '',
    DateTime? date,
    String? operationId,
  }) =>
      _serializeTaskWrites(() async {
        await _recoverRewardFunding();
        final entryId = operationId ?? newEntityId();
        if (_box.containsKey(_rewardLedgerKey(entryId))) return;
        final cleanAmount = amountRupees.clamp(0, 1 << 31).toInt();
        if (cleanAmount <= 0) {
          throw ArgumentError('Enter an amount greater than zero.');
        }
        final summary = getRewardMoneySummary();
        if (cleanAmount > summary.availableRupees) {
          throw ArgumentError('Not enough reward balance available.');
        }
        final entry = RewardLedgerEntry(
          id: entryId,
          date: date ?? DateTime.now(),
          type: RewardLedgerEntry.typeWithdrawal,
          amountRupees: cleanAmount,
          reason: reason.trim().isEmpty ? 'Reward used' : reason.trim(),
          goalId: goalId,
          goalName: goalName,
          note: note.trim(),
          balanceAfter: summary.availableRupees - cleanAmount,
        );
        await _writable.put(_rewardLedgerKey(entry.id), entry.toStorageList());
      });

  /// Reuse [operationId] when retrying the same funding intent after an error.
  Future<void> fundRewardGoal({
    required RewardGoal goal,
    required int amountRupees,
    String note = '',
    String? operationId,
  }) =>
      _serializeTaskWrites(() async {
        await _recoverRewardFunding();
        final entryId = operationId ?? newEntityId();
        if (_box.containsKey(_rewardLedgerKey(entryId))) return;
        final raw = _box.get(_rewardGoalKey(goal.id));
        if (raw == null) throw StateError('The reward goal no longer exists.');
        final current = RewardGoal.fromStorageList(raw);
        final cleanAmount = amountRupees.clamp(0, 1 << 31).toInt();
        if (cleanAmount <= 0) {
          throw ArgumentError('Enter an amount greater than zero.');
        }
        final summary = getRewardMoneySummary();
        if (cleanAmount > summary.availableRupees) {
          throw ArgumentError('Not enough reward balance available.');
        }
        final amountToApply =
            cleanAmount.clamp(0, current.remainingAmountRupees).toInt();
        if (amountToApply <= 0) return;
        final newSavedAmount = current.savedAmountRupees + amountToApply;
        final history = [
          ...current.history,
          RewardGoalHistoryEntry(
            date: DateTime.now(),
            title: '+ ₹$amountToApply added from reward balance',
            amountRupees: amountToApply,
            note: note.trim(),
          ),
          if (current.targetAmountRupees > 0 &&
              newSavedAmount >= current.targetAmountRupees &&
              !current.isAchieved)
            RewardGoalHistoryEntry(
                date: DateTime.now(),
                title: '🎉 Goal achieved',
                note: current.name),
        ];
        final updatedGoal = _normalizeRewardGoal(
          current.copyWith(
            savedAmountRupees: newSavedAmount,
            status: current.targetAmountRupees > 0 &&
                    newSavedAmount >= current.targetAmountRupees
                ? RewardGoal.statusAchieved
                : current.status,
            completedAt: current.targetAmountRupees > 0 &&
                    newSavedAmount >= current.targetAmountRupees
                ? (current.completedAt ?? DateTime.now())
                : current.completedAt,
            history: history,
          ),
        );
        final entry = RewardLedgerEntry(
          id: entryId,
          date: DateTime.now(),
          type: RewardLedgerEntry.typeGoalFunding,
          amountRupees: amountToApply,
          reason: 'Added to reward goal',
          goalId: current.id,
          goalName: current.name,
          note: note.trim(),
          balanceAfter: summary.availableRupees - amountToApply,
        );
        await _writable.put(_pendingRewardFundingKey, [
          _rewardGoalKey(updatedGoal.id),
          updatedGoal.toStorageList(),
          _rewardLedgerKey(entry.id),
          entry.toStorageList(),
        ]);
        await _box.flush();
        await _recoverRewardFunding();
      });

  Future<void> _recoverRewardFunding() async {
    final pending = _box.get(_pendingRewardFundingKey);
    if (pending == null) return;
    await _writable.putAll({
      pending[0] as String: pending[1] as List,
      pending[2] as String: pending[3] as List,
    });
    await _box.flush();
    await _writable.delete(_pendingRewardFundingKey);
    await _box.flush();
  }

  Future<void> refreshProductivitySnapshotsFromTasks(
      {bool onlyMissing = false}) async {
    // A current database usually has a snapshot for every represented day.
    // Check their keys before projecting the entire task and journal history.
    if (onlyMissing && !_hasPendingProductivitySnapshots()) return;
    final tasks = getAllTasksByDate();
    final dates = {
      for (final day in tasks.keys)
        if (!onlyMissing || !_box.containsKey(_productivityKey(day))) day,
      for (final key in _box.keys.whereType<String>())
        if (key.startsWith(_dirtyProductivityPrefix))
          DateTime.parse(key.substring(_dirtyProductivityPrefix.length)),
    };
    if (dates.isEmpty) return;
    final routineStreaks = _indexRoutineStreaks(tasks);
    final instructions = getInstructions();
    final snapshots = {
      for (final date in dates)
        date: calculateProductivitySnapshotForDate(date,
            routineStreaks: routineStreaks, instructions: instructions),
    };
    await _writable.putAll({
      for (final entry in snapshots.entries)
        _productivityKey(entry.key): entry.value.toStorageList(),
      for (final date in dates)
        dirtyProductivityKey(_formatKey(date)): const [],
    });
    final entries = <DateTime, List<JourneyEntry>>{};
    for (final entry in getAllJourneyEntries()) {
      if (entry.isAutoDailySummary) continue;
      final date = DateTime(entry.date.year, entry.date.month, entry.date.day);
      if (dates.contains(date)) (entries[date] ??= []).add(entry);
    }
    final lifetime = getLifetimeProductivityStats();
    for (final entry in snapshots.entries) {
      await _syncAutoJourneyForDate(entry.key,
          snapshot: entry.value,
          manualEntries: entries[entry.key] ?? const [],
          lifetime: lifetime);
      await _writable.delete(dirtyProductivityKey(_formatKey(entry.key)));
    }
  }

  bool _hasPendingProductivitySnapshots() {
    bool hasSnapshot(DateTime date) => _box.containsKey(_productivityKey(date));

    if (!hasSnapshot(DateTime.now())) return true;
    for (final key in _box.keys.whereType<String>()) {
      if (key.startsWith(_dirtyProductivityPrefix)) return true;
      final date = parseHiveTaskBucket(key);
      if (date != null && !hasSnapshot(date)) return true;
    }
    return _journalEntries().any((entry) => !hasSnapshot(entry.date));
  }

  Future<ProductivitySnapshot> recalculateProductivitySnapshotForDate(
      DateTime date) async {
    final snapshot = calculateProductivitySnapshotForDate(date);
    final dirty = dirtyProductivityKey(_formatKey(date));
    await _writable.putAll({
      _productivityKey(date): snapshot.toStorageList(),
      dirty: const [],
    });
    await _syncAutoJourneyForDate(date, snapshot: snapshot);
    await _writable.delete(dirty);
    return snapshot;
  }

  ProductivitySnapshot calculateProductivitySnapshotForDate(DateTime date,
      {Map<String, Map<DateTime, int>>? routineStreaks,
      List<InstructionRule>? instructions}) {
    final day = DateTime(date.year, date.month, date.day);
    final tasks = getTasksForDate(day);
    late final taskHistory = getAllTasksByDate().values;
    return calculateDailyProductivity(
      day,
      tasks: tasks,
      isDailyJournalTask: _isDailyJournalTask,
      routineStreakFor: (task) {
        final occurrence = _currentOccurrenceDate(task.repeatFrequency, day);
        return routineStreaks == null
            ? _routineCompletionStreakForDate(task, day, () => taskHistory)
            : routineStreaks[task.recurringSeriesKey]?[occurrence] ?? 0;
      },
      followedInstructions: _followedInstructionsForDate(day, instructions),
    );
  }

  Iterable<(InstructionRule, InstructionHistoryEntry)>
      _followedInstructionsForDate(
          DateTime day, List<InstructionRule>? instructions) sync* {
    for (final instruction in instructions ?? getInstructions()) {
      if (!instruction.enabled ||
          !_isSameDate(_instructionOccurrenceDate(instruction, day), day)) {
        continue;
      }
      final entry = instructionEntryForDate(instruction, day);
      if (entry != null && entry.followed) yield (instruction, entry);
    }
  }

  int? getTaskScheduledStartMinutes(Task task) =>
      scheduledTaskStartMinutes(task);

  String? _routineMoodTimelineLine(Task task, DateTime day) {
    if (!task.repeatTask ||
        _isDailyJournalTask(task) ||
        !isTaskCompletedForTimeTracking(task)) {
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

  int _routineCompletionStreakForDate(
      Task task, DateTime date, Iterable<List<Task>> Function() taskHistory) {
    if (!task.repeatTask || !isTaskCompletedForTimeTracking(task)) return 0;
    final frequency = _normalizedRepeatFrequency(task.repeatFrequency);
    final stepDays = frequency == 'daily'
        ? 1
        : frequency == 'weekly'
            ? 7
            : 0;
    if (stepDays == 0) return 0;

    final completedOccurrences = <DateTime>{};
    for (final tasks in taskHistory()) {
      for (final candidate in tasks) {
        if (_isSameRecurringSeriesIdentity(candidate, task) &&
            isTaskCompletedForTimeTracking(candidate)) {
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
      cursor = DateTime(cursor.year, cursor.month, cursor.day - stepDays);
    }
    return streak;
  }

  String _autoJourneyId(DateTime date) {
    return '$_autoJourneyPrefix${_formatKey(date)}';
  }

  Map<String, Map<DateTime, int>> _indexRoutineStreaks(
      Map<DateTime, List<Task>> tasks) {
    final completed = <String, Set<DateTime>>{};
    final steps = <String, int>{};
    for (final dayTasks in tasks.values) {
      for (final task in dayTasks) {
        if (!task.repeatTask || !isTaskCompletedForTimeTracking(task)) continue;
        final step = switch (task.normalizedRepeatFrequency) {
          'daily' => 1,
          'weekly' => 7,
          _ => 0,
        };
        if (step == 0) continue;
        final key = task.recurringSeriesKey;
        steps[key] = step;
        (completed[key] ??= {})
            .add(_currentOccurrenceDate(task.repeatFrequency, task.dueDate));
      }
    }
    final result = <String, Map<DateTime, int>>{};
    for (final entry in completed.entries) {
      final dates = entry.value.toList()..sort();
      final streaks = result[entry.key] = {};
      final step = steps[entry.key]!;
      for (final date in dates) {
        final previous = DateTime(date.year, date.month, date.day - step);
        streaks[date] = (streaks[previous] ?? 0) + 1;
      }
    }
    return result;
  }

  Future<void> _syncAutoJourneyForDate(DateTime date,
      {ProductivitySnapshot? snapshot,
      List<JourneyEntry>? manualEntries,
      LifetimeProductivityStats? lifetime}) async {
    final day = DateTime(date.year, date.month, date.day);
    snapshot ??= getProductivitySnapshotForDate(day);
    final tasks = getTasksForDate(day);
    final journal = getJournalEntryForDate(day);
    manualEntries ??= getAllJourneyEntries()
        .where((entry) =>
            !entry.isAutoDailySummary && _isSameDate(entry.date, day))
        .toList();
    final photoCount = manualEntries.where((entry) => entry.hasImage).length;
    lifetime ??= getLifetimeProductivityStats();
    final lines = <String>[
      '${_isSameDate(day, DateTime.now()) ? 'Today' : 'Day'} • ${_humanDate(day)}',
    ];

    for (final task in tasks) {
      final status = task.status.trim().toLowerCase();
      final minutes = taskRecordedMinutesForDay(task);
      if (isTaskCompletedForTimeTracking(task) && minutes > 0) {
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

      for (final phase in taskLeafSteps(taskSteps(task))
          .where((phase) => phase.isCompleted)) {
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

    final hasTaskActivity = tasks.any((task) =>
        !_isDailyJournalTask(task) || isTaskCompletedForTimeTracking(task));
    final hasActivity = snapshot.totalPoints > 0 ||
        hasTaskActivity ||
        journal != null ||
        manualEntries.isNotEmpty;
    final key = _journeyKey(_autoJourneyId(day));
    if (!hasActivity) {
      await _writable.delete(key);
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
    await _writable.put(key, entry.toStorageList());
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

  /// Returns the visible task buckets. Consumers such as task search can skip
  /// the derived Daily Journal tasks by setting [includeJournal] to false.
  Map<DateTime, List<Task>> getAllTasksByDate({bool includeJournal = true}) {
    final result = <DateTime, List<Task>>{};
    final move = _visibleTaskMove();

    for (final key in _box.keys) {
      if (key is! String) continue;

      final parsedDate = parseHiveTaskBucket(key);
      if (parsedDate == null) continue;

      final tasks = _box.get(key);
      if (tasks == null) continue;

      final day = DateTime(parsedDate.year, parsedDate.month, parsedDate.day);
      final hiddenId =
          move != null && move.sourceKeys.contains(key) ? move.taskId : null;
      final projected = _dedupeRecurringTasksForDate(
        tasks
            .cast<Task>()
            .where((task) => task.id != hiddenId && !_isDailyJournalTask(task))
            .map((task) => _withStoredCalendarDate(task, day)),
      );
      if (includeJournal) projected.add(_dailyJournalTaskForDate(day));
      result[day] = projected;
    }

    if (!includeJournal) return result;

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

  Future<void> saveMotivationMotto(MotivationMotto motto) =>
      _serializeTaskWrites(() async {
        final mottos = getMotivationMottos();
        final index = mottos.indexWhere((item) => item.id == motto.id);
        if (index >= 0) {
          mottos[index] = motto;
        } else {
          mottos.insert(0, motto);
        }
        await _saveMotivationMottos(mottos);
      });

  Future<void> deleteMotivationMotto(String id) =>
      _serializeTaskWrites(() async {
        final mottos = getMotivationMottos()
          ..removeWhere((item) => item.id == id);
        await _saveMotivationMottos(mottos);
      });

  Future<void> setMotivationMottoFlag(String id,
          {bool? favorite, bool? pinned, bool? todaysMotto, bool? enabled}) =>
      _serializeTaskWrites(() async {
        final mottos = getMotivationMottos()
            .map((motto) => motto.copyWith(
                  favorite: motto.id == id
                      ? (favorite ?? motto.favorite)
                      : motto.favorite,
                  pinned: pinned == true
                      ? motto.id == id
                      : (motto.id == id
                          ? (pinned ?? motto.pinned)
                          : motto.pinned),
                  todaysMotto: todaysMotto == true
                      ? motto.id == id
                      : (motto.id == id
                          ? (todaysMotto ?? motto.todaysMotto)
                          : motto.todaysMotto),
                  enabled: motto.id == id
                      ? (enabled ?? motto.enabled)
                      : motto.enabled,
                ))
            .toList();
        await _saveMotivationMottos(mottos);
      });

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

  Future<void> markMotivationMottoShown(String id) =>
      _serializeTaskWrites(() async {
        final mottos = getMotivationMottos()
            .map((motto) => motto.id == id
                ? motto.copyWith(
                    lastShownAt: DateTime.now(), showCount: motto.showCount + 1)
                : motto)
            .toList();
        await _saveMotivationMottos(mottos);
      });

  MottoReminderSettings getMottoReminderSettings() {
    final raw = _box.get(_mottoSettingsKey);
    if (raw is List && raw.isNotEmpty && raw.first is Map) {
      return MottoReminderSettings.fromMap(raw.first as Map);
    }
    return const MottoReminderSettings();
  }

  Future<void> saveMottoReminderSettings(MottoReminderSettings settings) async {
    await _writable.put(_mottoSettingsKey, <Map<String, dynamic>>[settings.toMap()]);
  }

  Future<void> _saveMotivationMottos(List<MotivationMotto> mottos) async {
    await _writable.put(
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
