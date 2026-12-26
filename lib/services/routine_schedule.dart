import '../models/task_model.dart';
import '../utils/task_time_utils.dart';

const _defaultScheduleBonusPoints = 20;

RoutineTimingBonus routineTimingBonusForTask(Task task) {
  final schedule = _routineScheduleForTask(task);
  if (schedule == null || !isTaskCompletedForTimeTracking(task)) {
    return const RoutineTimingBonus.none();
  }

  var completed = (task.dueDate.hour * 60) + task.dueDate.minute;
  final start = schedule.startMinutes;
  var end = schedule.endMinutes;
  if (end < start) {
    end += 24 * 60;
    if (completed < start) completed += 24 * 60;
  }

  if (completed < start || completed > end) {
    return const RoutineTimingBonus.none();
  }

  return RoutineTimingBonus(
    points: schedule.bonusPoints,
    xp: (schedule.bonusPoints / 4).round(),
    reason:
        'On time within ${_formatScheduleMinutes(schedule.startMinutes)}–${_formatScheduleMinutes(schedule.endMinutes)} window',
  );
}

/// Scheduled time comes from schedule metadata, never the completion timestamp.
int? scheduledTaskStartMinutes(Task task) =>
    _routineScheduleForTask(task)?.startMinutes ??
    (task.hourSlot == null ? null : task.hourSlot! * 60);

/// Move a phone-compatible schedule window without changing its length or
/// bonus. New windows use the same defaults as the phone task editor.
String taskDescriptionWithScheduleStart(Task task, int? minute) {
  if (minute == scheduledTaskStartMinutes(task)) return task.description;
  final description = stripTaskSchedule(task.description);
  if (minute == null) return description;
  final old = _routineScheduleForTask(task);
  final duration = old == null
      ? (task.repeatTask ? 30 : 60)
      : (old.endMinutes - old.startMinutes) % 1440;
  final bonus =
      old?.bonusPoints ?? (task.repeatTask ? _defaultScheduleBonusPoints : 0);
  String clock(int time) =>
      '${(time ~/ 60).toString().padLeft(2, '0')}:${(time % 60).toString().padLeft(2, '0')}';
  return [
    if (description.isNotEmpty) description,
    '$scheduleStartMarker ${clock(minute)}',
    '$scheduleEndMarker ${clock((minute + duration) % 1440)}',
    '$scheduleBonusMarker $bonus',
  ].join('\n');
}

_RoutineSchedule? _routineScheduleForTask(Task task) {
  int? start;
  int? end;
  int? bonus;
  int? legacy;

  for (final line in task.description.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.startsWith(scheduleStartMarker)) {
      start = _parseScheduleMinutes(
          trimmed.substring(scheduleStartMarker.length).trim());
    } else if (trimmed.startsWith(scheduleEndMarker)) {
      end = _parseScheduleMinutes(
          trimmed.substring(scheduleEndMarker.length).trim());
    } else if (trimmed.startsWith(scheduleBonusMarker)) {
      bonus = int.tryParse(
        trimmed
            .substring(scheduleBonusMarker.length)
            .replaceAll('points', '')
            .trim(),
      );
    } else if (trimmed.startsWith(legacyScheduledTimeMarker)) {
      legacy = _parseScheduleMinutes(
          trimmed.substring(legacyScheduledTimeMarker.length).trim());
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

class RoutineTimingBonus {
  final int points;
  final int xp;
  final String reason;

  const RoutineTimingBonus(
      {required this.points, required this.xp, required this.reason});

  const RoutineTimingBonus.none()
      : points = 0,
        xp = 0,
        reason = '';
}
