import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/utils/calendar_task_counts.dart';

void main() {
  test('counts preserve calendar dates and stored task status rules', () {
    final yesterday = DateTime(2025, 3, 8, 23, 59);
    final today = DateTime(2025, 3, 9, 1);
    final tasks = [
      Task(
          task: 'Normalized completion',
          dueDate: yesterday,
          status: ' completed '),
      Task(
          task: 'Done flag',
          dueDate: yesterday,
          done: true,
          status: 'Cancelled'),
      Task(task: 'Cancelled plan', dueDate: yesterday, status: 'Cancelled'),
      Task(task: 'Historical status', dueDate: yesterday, status: 'cancelled'),
      Task(task: 'Past due task', dueDate: yesterday),
      Task(task: 'Earlier today', dueDate: today),
      Task(task: 'Future task', dueDate: DateTime(2025, 3, 10)),
    ];

    expect(
      countCalendarTaskStatuses(tasks, asOf: DateTime(2025, 3, 9, 22)),
      (completed: 2, pending: 4, overdue: 2),
    );
  });
}
