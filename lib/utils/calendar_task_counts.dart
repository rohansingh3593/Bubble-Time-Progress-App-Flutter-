import '../models/task_model.dart';

/// Overdue tasks also count as pending. Only the stored cancellation label
/// excludes an unfinished task from both counts.
({int completed, int pending, int overdue}) countCalendarTaskStatuses(
  Iterable<Task> tasks, {
  required DateTime asOf,
}) {
  final today = DateTime(asOf.year, asOf.month, asOf.day);
  var completed = 0;
  var pending = 0;
  var overdue = 0;
  for (final task in tasks) {
    if (task.done || task.status.trim().toLowerCase() == 'completed') {
      completed++;
    } else if (task.status != 'Cancelled') {
      pending++;
      final due = task.dueDate;
      if (DateTime(due.year, due.month, due.day).isBefore(today)) {
        overdue++;
      }
    }
  }
  return (completed: completed, pending: pending, overdue: overdue);
}
