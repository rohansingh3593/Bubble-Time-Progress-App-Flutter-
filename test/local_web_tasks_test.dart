import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/utils/calendar_dates.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final day = DateTime(2024, 12, 31);
  final next = addCalendarDays(day, 1);
  late Directory directory;
  late HiveService store;

  HiveService service({bool cloud = false}) => HiveService.forTesting(
        boxName: cloud ? 'cloud_planner' : 'local_planner',
        cloudSyncAvailable: cloud,
        apiBaseUrl: 'https://example.invalid',
        webSocketUrl: 'wss://example.invalid/ws',
      );
  bool active() => true;
  List<Map<String, dynamic>> rows(DateTime date) =>
      store.localWebWeek(date)['days'][date.weekday - 1]['tasks']
          as List<Map<String, dynamic>>;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('local_web_tasks_');
    Hive.init(directory.path);
    store = service();
    expect(store.localWebAllowed, isFalse);
    await store.init();
    expect(store.localWebAllowed, isTrue);
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('only a ready, unlinked, local store can be read or edited', () async {
    final cloud = service(cloud: true);
    await cloud.init();
    expect(cloud.localWebAllowed, isFalse);
    expect(() => cloud.localWebWeek(day), throwsStateError);
    final box = Hive.box<List>(store.boxName);
    for (final key in ['__meta_cloud_account__', '__cloud_pending__queued']) {
      await box.put(key, ['preserve']);
      expect(store.localWebAllowed, isFalse);
      expect(() => store.localWebWeek(day), throwsStateError);
      await expectLater(
        store.localWebAdd(day, 'Blocked', 'Work', 'High', 0, active),
        throwsStateError,
      );
      expect(box.get(key), ['preserve']);
      await box.delete(key);
    }
    expect(rows(day), isEmpty);
    await box.close();
    expect(store.localWebAllowed, isFalse);
  });

  test(
    'week crosses years and omits private fields and duplicate carryover',
    () async {
      await store.saveJournalEntry(
        JournalEntry(
          date: day,
          mood: 'Happy',
          reflection: 'Private entry',
          completedTasks: 0,
          totalTasks: 0,
          productivityScore: 0,
        ),
      );
      final planned = Task(
        task: 'Review',
        dueDate: day,
        description:
            'Private notes\n⏰ Schedule Start: 09:15\n⏰ Schedule End: 10:15',
        delegatedTo: 'Private contact',
      );
      for (final task in [
        Task(task: 'Unscheduled', dueDate: day),
        Task(task: 'Cancelled', dueDate: day, status: 'Cancelled'),
        Task(
          task: 'Disabled',
          dueDate: day,
          repeatTask: true,
          routineEnabled: false,
        ),
        planned,
      ]) {
        await store.addTask(day, task);
      }
      final week = store.localWebWeek(day);
      expect(week['selected'], '2024-12-31');
      final days = week['days'] as List;
      expect(days, hasLength(7));
      expect(days.first['date'], '2024-12-30');
      expect(days.last['date'], '2025-01-05');
      expect(jsonEncode(week), isNot(contains('Private')));
      expect(rows(day).map((row) => row['title']), ['Review', 'Unscheduled']);
      expect(rows(day).first, {
        'id': planned.id,
        'title': 'Review',
        'category': 'Personal',
        'priority': 'Medium',
        'minute': 555,
        'routine': false,
        'done': false,
        'lock': null,
      });
      expect(rows(next), isEmpty);
      for (final (date, id) in [
        (next, planned.id),
        (day, 'journal:2024-12-31'),
      ]) {
        await expectLater(
          store.localWebComplete(date, id, true, active),
          throwsStateError,
        );
      }
      expect(store.findStoredTask(planned.id)?.done, isFalse);
    },
  );

  test(
    'web and phone share task identity, schedule, completion and points',
    () async {
      await store.localWebAdd(
        day,
        '  Check build  ',
        'Work',
        'High',
        600,
        active,
      );
      final task = store.getMasterTaskOccurrencesForDate(day).single;
      expect(task.task, 'Check build');
      expect(task.category, 'Work');
      expect(task.priority, 'High');
      expect(task.dueDate.hour, 10);
      expect(task.hourSlot, 10);
      await store.localWebComplete(day, task.id, true, active);
      final timestamp = store.findStoredTask(task.id)!.dueDate;
      await store.localWebComplete(day, task.id, true, active);
      expect(store.findStoredTask(task.id)!.dueDate, timestamp);
      expect(store.getProductivitySnapshotForDate(day).completedTasks, 1);
      expect(rows(day).single['minute'], 600);
      expect(rows(day).single['done'], isTrue);
      await store.localWebComplete(day, task.id, false, active);
      expect(store.findStoredTask(task.id)!.done, isFalse);
      expect(store.getProductivitySnapshotForDate(day).completedTasks, 0);
    },
  );

  test('completing a projected routine changes just that occurrence', () async {
    final routine = Task(
      task: 'Walk',
      dueDate: day,
      repeatTask: true,
      repeatFrequency: 'Daily',
    );
    await store.addTask(day, routine);
    final id = rows(next).single['id'] as String;
    expect(store.findStoredTask(id), isNull);
    await store.localWebComplete(next, id, true, active);
    expect(rows(next).single['done'], isTrue);
    expect(rows(day).single['done'], isFalse);
    expect(
      store.findStoredTask(id)?.recurringSeriesId,
      routine.recurringSeriesId,
    );
    expect(store.getProductivitySnapshotForDate(next).routineCompletions, 1);
  });

  test(
    'future tasks and newly linked instructions cannot bypass phone checks',
    () async {
      final tomorrow = addCalendarDays(DateTime.now(), 1);
      await store.localWebAdd(
        tomorrow,
        'Call',
        'Personal',
        'Low',
        null,
        active,
      );
      final future = rows(tomorrow).single;
      expect(future['lock'], isNotNull);
      await expectLater(
        store.localWebComplete(tomorrow, future['id'], true, active),
        throwsStateError,
      );
      await store.localWebAdd(day, 'Read', 'Personal', 'Medium', 0, active);
      final original = rows(day).single;
      expect(original['lock'], isNull);
      final ruleWrite = store.saveInstruction(
        InstructionRule(
          id: 'rule',
          name: 'Private reminder',
          createdAt: day,
          linkedTask: 'read',
        ),
      );
      final complete = store.localWebComplete(
        day,
        original['id'],
        true,
        active,
      );
      await expectLater(complete, throwsStateError);
      await ruleWrite;
      expect(rows(day).single['lock'], isNotNull);
      expect(rows(day).single['done'], isFalse);
      expect(store.getInstructions().single.history, isEmpty);
    },
  );

  test(
    'session revocation cancels writes waiting behind a phone edit',
    () async {
      var authorized = true;
      final task = Task(task: 'Existing', dueDate: day);
      final phone = store.addTask(day, task);
      final add = store.localWebAdd(
        day,
        'Late',
        'Work',
        'Low',
        1380,
        () => authorized,
      );
      final change = store.localWebComplete(
        day,
        task.id,
        true,
        () => authorized,
      );
      authorized = false;
      await Future.wait([
        phone,
        expectLater(add, throwsStateError),
        expectLater(change, throwsStateError),
      ]);
      expect(rows(day).single['done'], isFalse);
    },
  );

  test('invalid quick-add inputs never reach storage', () async {
    for (final (title, category, priority, minute) in [
      (' ', 'Personal', 'Low', 0),
      ('a' * 161, 'Work', 'Low', 0),
      ('Hidden', 'Journal', 'Low', 0),
      ('Bad priority', 'Work', 'Top', 0),
      ('Negative', 'Personal', 'High', -60),
      ('Fraction', 'Personal', 'High', 90),
      ('Next day', 'Personal', 'High', 1440),
    ]) {
      await expectLater(
        store.localWebAdd(day, title, category, priority, minute, active),
        throwsStateError,
      );
    }
    expect(rows(day), isEmpty);
  });
}
