part of 'hive_service.dart';

/// Only exposes the day planner. The paired browser never receives a Hive
/// record, a task's description, or any of its attached content.
extension LocalWebTasks on HiveService {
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

  String? _webLock(
    Task task,
    DateTime day,
    DateTime today,
    List<InstructionRule> rules,
  ) {
    if (day.isAfter(today)) return 'Available on the task date.';
    if (rules.any((rule) => rule.enabled && rule.isLinkedToTask(task.task))) {
      return 'Review linked instructions on your phone.';
    }
    return null;
  }

  Map<String, dynamic> localWebWeek(DateTime selected) {
    _requireLocalWeb();
    final today = addCalendarDays(DateTime.now(), 0);
    final monday = startOfCalendarWeek(selected);
    final history = getAllTasksByDate(includeJournal: false);
    final rules = getTaskLinkedInstructions();
    return {
      'today': _formatKey(today),
      'selected': _formatKey(selected),
      'days': List.generate(7, (index) {
        final day = addCalendarDays(monday, index);
        final tasks = [
          for (final task in _webOccurrences(day, history))
            <String, dynamic>{
              'id': task.id,
              'title': task.task,
              'category': task.category,
              'priority': task.priority,
              'minute': getTaskScheduledStartMinutes(task),
              'routine': task.repeatTask,
              'done': task.isCompleted,
              'lock': _webLock(task, day, today, rules),
            },
        ]..sort(
            (a, b) => ((a['minute'] as int?) ?? 1440).compareTo(
              (b['minute'] as int?) ?? 1440,
            ),
          );
        return <String, dynamic>{'date': _formatKey(day), 'tasks': tasks};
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

  Future<void> localWebAdd(
    DateTime day,
    String title,
    String category,
    String priority,
    int? minute,
    bool Function() active,
  ) =>
      _localWebWrite(active, () {
        final name = title.trim();
        if (name.isEmpty ||
            name.length > 160 ||
            !const {'Personal', 'Work'}.contains(category) ||
            !const {'Medium', 'High', 'Low'}.contains(priority) ||
            (minute != null &&
                (minute < 0 || minute > 1380 || minute % 60 != 0))) {
          throw StateError('Check the task details and try again.');
        }
        final hour = minute == null ? null : minute ~/ 60;
        final task = Task(
          task: name,
          dueDate: DateTime(day.year, day.month, day.day, hour ?? 0),
          hourSlot: hour,
          priority: priority,
          category: category,
        );
        return _addTask(day, task);
      });

  Future<void> localWebComplete(
    DateTime day,
    String id,
    bool done,
    bool Function() active,
  ) =>
      _localWebWrite(active, () async {
        final date = addCalendarDays(day, 0);
        final history = getAllTasksByDate(includeJournal: false);
        final matches = _webOccurrences(
          date,
          history,
        ).where((task) => task.id == id).toList();
        if (matches.length != 1) {
          throw StateError('Task changed. Refresh the planner and try again.');
        }
        final task = matches.single;
        final lock = _webLock(
          task,
          date,
          addCalendarDays(DateTime.now(), 0),
          getTaskLinkedInstructions(),
        );
        if (lock != null) throw StateError(lock);
        if (task.isCompleted == done) return;
        await _setTaskOccurrenceCompleted(task, date, done);
      });
}
