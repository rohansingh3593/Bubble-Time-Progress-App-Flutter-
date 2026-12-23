part of 'hive_service.dart';

/// The paired browser receives a planner projection, never raw Hive records,
/// task descriptions, linked instructions, attachments or journal entries.
extension LocalWebTasks on HiveService {
  static const priorities = [
    'Low',
    'Medium',
    'High',
    'Very High',
    'Urgent (Now)'
  ];

  // Disconnecting an account doesn't unlink its box. A disconnected box can
  // still enqueue cloud mutations, even in a build with sync disabled.
  bool get localWebAllowed =>
      _localStoreReady &&
      _box.isOpen &&
      !cloudSyncAvailable &&
      !_queuesCloudWrites &&
      _pendingCloudKeys.isEmpty;

  void _requireLocalWeb() {
    if (!localWebAllowed) {
      throw StateError('Desktop access requires local-only storage.');
    }
  }

  List<String> get localWebCategories {
    _requireLocalWeb();
    return getCategories()
        .where((name) => name != HiveService._dailyJournalCategory)
        .toList();
  }

  Iterable<Task> _webOccurrences(
    DateTime day,
    Map<DateTime, List<Task>> history,
  ) =>
      getMasterTaskOccurrencesForDate(day, taskHistory: history).where(
        (task) =>
            task.status.trim().toLowerCase() != 'cancelled' &&
            (task.repeatTask
                ? task.routineEnabled
                : _isSameDate(task.dueDate, day)),
      );

  String? _webInstructionLock(String title, List<InstructionRule> rules) {
    if (rules.any((rule) => rule.enabled && rule.isLinkedToTask(title))) {
      return 'Review linked instructions on your phone.';
    }
    return null;
  }

  // Compare only fields a desktop editor can change or act upon. A private
  // phone edit need not block a rename: we patch the latest record in Hive.
  String _webRevision(Task task, int? minute) => jsonEncode([
        task.task,
        task.category,
        task.priority,
        minute,
        task.isCompleted,
        task.repeatTask ? task.normalizedRepeatFrequency : null,
      ]);

  Map<String, dynamic> localWebWeek(DateTime selected) {
    _requireLocalWeb();
    final today = addCalendarDays(DateTime.now(), 0);
    final monday = startOfCalendarWeek(selected);
    final history = getAllTasksByDate(includeJournal: false);
    final rules = getTaskLinkedInstructions();
    final streaks = _indexRoutineStreaks(history);
    return {
      'today': _formatKey(today),
      'selected': _formatKey(selected),
      'categories': localWebCategories,
      'days': List.generate(7, (index) {
        final day = addCalendarDays(monday, index);
        final tasks = _webOccurrences(day, history).map((task) {
          final minute = getTaskScheduledStartMinutes(task);
          final linked = _webInstructionLock(task.task, rules);
          return <String, dynamic>{
            'id': task.id,
            'title': task.task,
            'category': task.category,
            'priority': task.priority,
            'minute': minute,
            'routine': task.repeatTask,
            'done': task.isCompleted,
            'lock': day.isAfter(today) ? 'Available on the task date.' : linked,
            'editLock': linked,
            'revision': _webRevision(task, minute),
            if (task.repeatTask) ...{
              'frequency': task.normalizedRepeatFrequency,
              'streak': streaks[task.recurringSeriesKey]
                      ?[_currentOccurrenceDate(task.repeatFrequency, day)] ??
                  0,
            },
          };
        }).toList()
          ..sort((a, b) => ((a['minute'] as int?) ?? 1440).compareTo(
                (b['minute'] as int?) ?? 1440,
              ));
        return <String, dynamic>{
          'date': _formatKey(day),
          'tasks': tasks,
          'wellness': _readWellness(day),
        };
      }),
    };
  }

  Future<void> _localWebWrite(
    bool Function() active,
    Future<void> Function() action,
  ) async {
    _requireLocalWeb();
    // A disconnect or a phone edit may happen while waiting in the queue.
    await _serializeTaskWrites(() {
      _requireLocalWeb();
      if (!active()) throw StateError('Desktop session ended.');
      return action();
    });
  }

  void _validateWebTask(
    DateTime target,
    String title,
    String category,
    String priority,
    int? minute, {
    Task? original,
  }) {
    if (!isSupportedCalendarDate(target) ||
        title.trim().isEmpty ||
        title.length > 160 ||
        title.contains(RegExp(r'[\x00-\x1f\x7f]')) ||
        (category != original?.category &&
            !localWebCategories.contains(category)) ||
        (priority != original?.priority && !priorities.contains(priority)) ||
        (minute != null && (minute < 0 || minute >= 1440))) {
      throw StateError('Check the task details and try again.');
    }
  }

  Task _webTaskForWrite(DateTime day, String id, String? revision) {
    final matches =
        _webOccurrences(day, getAllTasksByDate(includeJournal: false))
            .where((task) => task.id == id)
            .toList();
    if (matches.length != 1) {
      throw StateError('Task changed. Refresh the planner and try again.');
    }
    final task = matches.single;
    final lock = _webInstructionLock(task.task, getTaskLinkedInstructions());
    if (lock != null) throw StateError(lock);
    if (revision != null &&
        revision != _webRevision(task, getTaskScheduledStartMinutes(task))) {
      throw StateError('Task changed. Refresh the planner and try again.');
    }
    return task;
  }

  Future<void> localWebAdd(
    DateTime day,
    String title,
    String category,
    String priority,
    int? minute,
    bool Function() active, {
    bool routine = false,
  }) =>
      _localWebWrite(active, () {
        _validateWebTask(day, title, category, priority, minute);
        final task = Task(
          task: title.trim(),
          dueDate: DateTime(day.year, day.month, day.day, 0, minute ?? 0),
          priority: priority,
          category: category,
          repeatTask: routine,
          repeatFrequency: routine ? 'Daily' : null,
          status: routine ? 'Not Updated' : 'Not Started',
        );
        task.description = taskDescriptionWithScheduleStart(task, minute);
        task.hourSlot = minute == null ? null : minute ~/ 60;
        return _addTask(day, task);
      });

  Future<void> localWebEdit(
    DateTime day,
    String id,
    String revision,
    DateTime target,
    String title,
    String category,
    String priority,
    int? minute,
    bool Function() active,
  ) =>
      _localWebWrite(active, () async {
        final original = _webTaskForWrite(day, id, revision);
        _validateWebTask(target, title, category, priority, minute,
            original: original);
        final name = title.trim();
        final moved = !_isSameDate(day, target);
        if (moved && (original.repeatTask || original.isCompleted)) {
          throw StateError('Only open, non-repeating tasks can move dates.');
        }
        final lock = _webInstructionLock(name, getTaskLinkedInstructions());
        if (lock != null) throw StateError(lock);
        // Legacy series used their name and category as identity. Give the
        // series a stable ID if either changes, avoiding accidental merges.
        final seriesId = original.repeatTask &&
                original.recurringSeriesId == null &&
                (name != original.task || category != original.category)
            ? newEntityId()
            : original.recurringSeriesId;
        final timeChanged = getTaskScheduledStartMinutes(original) != minute;
        Task patch(Task task) {
          final updated = task.copyWith(
            task: name == original.task ? task.task : name,
            category: category == original.category ? task.category : category,
            priority: priority == original.priority ? task.priority : priority,
            recurringSeriesId: seriesId,
            dueDate:
                !task.repeatTask && !task.isCompleted && (moved || timeChanged)
                    ? DateTime(
                        target.year, target.month, target.day, 0, minute ?? 0)
                    : task.dueDate,
          );
          if (timeChanged) {
            updated.description =
                taskDescriptionWithScheduleStart(task, minute);
            updated.hourSlot = minute == null ? null : minute ~/ 60;
          }
          return updated;
        }

        final updated = patch(original);
        if (_isDailyJournalTask(updated)) {
          throw StateError('Reserved for the daily journal.');
        }
        final changed = original.repeatTask
            ? await _updateRecurringTaskSeriesByReference(original, updated,
                patchOccurrence: patch)
            : await _updateTaskByReference(original, updated);
        if (!changed) throw StateError('Task no longer exists.');
      });

  Future<void> localWebComplete(
    DateTime day,
    String id,
    bool done,
    bool Function() active, {
    String? revision,
  }) =>
      _localWebWrite(active, () async {
        final date = addCalendarDays(day, 0);
        if (date.isAfter(addCalendarDays(DateTime.now(), 0))) {
          throw StateError('Available on the task date.');
        }
        final task = _webTaskForWrite(date, id, revision);
        if (task.isCompleted == done) return;
        await _setTaskOccurrenceCompleted(task, date, done);
      });
}
