import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final storage = HiveService.instance;
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('routine_history_');
    Hive.init(directory.path);
    await storage.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<List<Task>> completeFourOccurrences(String frequency, int step) async {
    final routine = Task(
      task: 'Review completed work',
      dueDate: DateTime(2024, 12, 29),
      repeatTask: true,
      repeatFrequency: frequency,
      estimatedMinutes: 15,
    );
    await storage.addTask(routine.dueDate, routine);
    final records = <Task>[];
    for (var offset = 0; offset < 4; offset++) {
      final dueDate = DateTime(2024, 12, 29 + offset * step);
      final occurrence =
          storage.getMasterTaskOccurrencesForDate(dueDate).single;
      await storage.setTaskOccurrenceCompleted(occurrence, dueDate, true);
      records.add(storage.findStoredTask(occurrence.id)!);
    }
    return records;
  }

  void expectMilestone(Task record, int points) {
    final snapshot = storage.getProductivitySnapshotForDate(record.dueDate);
    expect(snapshot.routineCompletions, 1);
    expect(snapshot.streakBonusPoints, points);
    final summary = storage.getAllJourneyEntries().singleWhere((entry) =>
        entry.isAutoDailySummary &&
        DateTime(entry.date.year, entry.date.month, entry.date.day) ==
            DateTime(
                record.dueDate.year, record.dueDate.month, record.dueDate.day));
    expect(
        summary.description.contains('3-day streak milestone'), points == 10);
  }

  for (final (frequency, step) in [('Daily', 1), ('Weekly', 7)]) {
    test('$frequency milestones follow history deletion and restart', () async {
      final records = await completeFourOccurrences(frequency, step);
      expectMilestone(records[2], 10);
      expectMilestone(records[3], 0);

      expect(await storage.deleteTaskByReference(records.first), isTrue);
      expect(storage.findStoredTask(records.first.id), isNull);
      expectMilestone(records[2], 0);
      expectMilestone(records[3], 10);

      await Hive.close();
      await storage.init();
      expect(storage.findStoredTask(records.first.id), isNull);
      for (final record in records.skip(1)) {
        final restored = storage.findStoredTask(record.id)!;
        expect(restored.done, isTrue);
        expect(restored.recurringSeriesId, record.recurringSeriesId);
        expect(restored.estimatedMinutes, 15);
      }
      expectMilestone(records[2], 0);
      expectMilestone(records[3], 10);
    });
  }

  test('moving an earlier routine completion refreshes both streak milestones',
      () async {
    final records = await completeFourOccurrences('Daily', 1);
    expectMilestone(records[2], 10);
    expectMilestone(records[3], 0);
    final newDate = DateTime(2024, 12, 27);
    expect(
      await storage.updateTaskByReference(
        records.first,
        records.first.copyWith(dueDate: newDate),
      ),
      isTrue,
    );
    expect(storage.findStoredTask(records.first.id)?.dueDate, newDate);
    expectMilestone(records[2], 0);
    expectMilestone(records[3], 10);
  });

  test('repeated completion keeps the original time and one next occurrence',
      () async {
    final recordedTime = DateTime(2024, 12, 31, 9, 15, 30, 123);
    final routine = Task(
      task: 'Review completed work',
      dueDate: recordedTime,
      repeatTask: true,
      repeatFrequency: 'Daily',
      done: true,
      status: 'Completed',
    );
    await storage.addTask(recordedTime, routine);
    await Future.wait([
      storage.setTaskOccurrenceCompleted(routine, recordedTime, true),
      storage.setTaskOccurrenceCompleted(routine, recordedTime, true),
    ]);
    expect(storage.findStoredTask(routine.id)?.dueDate, recordedTime);
    final next = storage.getMasterTaskOccurrencesForDate(DateTime(2025)).single;
    expect(next.recurringSeriesId, routine.recurringSeriesId);
    expect(next.done, isFalse);
    expect(
      storage
          .getTasksForDate(DateTime(2025))
          .where((task) => task.recurringSeriesId == routine.recurringSeriesId)
          .map((task) => task.id),
      [next.id],
    );
  });
}
