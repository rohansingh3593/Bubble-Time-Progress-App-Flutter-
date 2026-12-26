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

  HiveService service() => HiveService.forTesting(boxName: 'local_planner');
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

  test('desktop access follows local storage readiness', () async {
    final box = Hive.box<List>(store.boxName);
    expect(rows(day), isEmpty);
    await box.close();
    expect(store.localWebAllowed, isFalse);
    expect(() => store.localWebWeek(day), throwsStateError);
    await expectLater(
      store.localWebAdd(day, 'Blocked', 'Work', 'High', 0, active),
      throwsStateError,
    );
  });

  test('legacy sync data survives a local reopen and desktop edits', () async {
    final oldTask = Task(id: 'existing', task: 'Existing task', dueDate: day);
    await store.addTask(day, oldTask);
    final box = Hive.box<List>(store.boxName);
    const accountKey = '__meta_cloud_account__';
    const pendingKey = '__cloud_pending__existing';
    const account = ['https://example.invalid', 'previous-owner'];
    await box.putAll({
      '__meta_schema_version__': [4],
      accountKey: account,
      pendingKey: [false, oldTask],
    });
    await box.close();

    store = service();
    await store.init();
    expect(store.localWebAllowed, isTrue);
    expect(rows(day).single['id'], oldTask.id);
    await store.localWebAdd(day, 'New local task', 'Work', 'High', 600, active);
    expect(rows(day).map((row) => row['title']),
        unorderedEquals(['Existing task', 'New local task']));

    final reopened = Hive.box<List>(store.boxName);
    expect(reopened.get('__meta_schema_version__'), [5]);
    expect(reopened.get(accountKey), account);
    final pending = reopened.get(pendingKey)!;
    expect(pending.first, isFalse);
    expect((pending[1] as Task).task, oldTask.task);
    expect(
        reopened.keys
            .whereType<String>()
            .where((key) => key.startsWith('__cloud_pending__')),
        [pendingKey]);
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
        'editLock': null,
        'revision': isA<String>(),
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
      ('Hidden\nmarker', 'Personal', 'High', 90),
      ('Next day', 'Personal', 'High', 1440),
    ]) {
      await expectLater(
        store.localWebAdd(day, title, category, priority, minute, active),
        throwsStateError,
      );
    }
    expect(rows(day), isEmpty);
  });

  test('scheduled task survives a year-crossing edit and a full reopen',
      () async {
    await store.addCategory('Education');
    expect(store.localWebWeek(day)['categories'],
        containsAll(['Fitness', 'Self-care', 'Education']));
    expect(store.localWebCategories, isNot(contains('Journal')));
    await store.localWebAdd(
        day, 'Exam', 'Education', 'Very High', 1439, active);
    final record = rows(day).single;
    final id = record['id'] as String;
    expect(record['minute'], 1439);
    final task = store.findStoredTask(id)!;
    expect(task.description, contains('⏰ Schedule End: 00:59'));
    expect(task.hourSlot, 23);
    await store.localWebEdit(day, id, record['revision'], next, 'Exam 2',
        'Self-care', 'Urgent (Now)', 555, active);
    expect(rows(day), isEmpty);
    expect(rows(next).single['id'], id);
    expect(rows(next).single['minute'], 555);
    final phone = store.findStoredTask(id)!;
    expect(phone.task, 'Exam 2');
    expect(phone.dueDate, DateTime(2025, 1, 1, 9, 15));
    expect(phone.hourSlot, 9);
    await store.setTaskOccurrenceCompleted(phone, next, true);
    expect(store.getProductivitySnapshotForDate(day).completedTasks, 0);
    expect(store.getProductivitySnapshotForDate(next).completedTasks, 1);
    expect(rows(next).single['done'], isTrue);
    expect(rows(next).single['minute'], 555);
    await store.localWebComplete(next, id, false, active,
        revision: rows(next).single['revision']);
    expect(store.findStoredTask(id)?.done, isFalse);
    expect(rows(next).single['minute'], 555);
    await Hive.close();
    store = service();
    await store.init();
    expect(rows(day), isEmpty);
    expect(rows(next).single['id'], id);
    expect(rows(next).single['minute'], 555);
  });

  test('a web patch preserves private metadata and overnight schedule length',
      () async {
    final phone = Task(
      task: 'Run',
      dueDate: day,
      category: 'Archived category',
      priority: 'Important',
      description:
          'Private description\n⏰ Schedule Start: 23:45\n⏰ Schedule End: 00:20\n⏰ Schedule Bonus: 30',
      delegatedTo: 'Private person',
      urgent: true,
      estimatedMinutes: 47,
      hourSlot: 23,
      colorValue: 0xff112233,
    );
    await store.addTask(day, phone);
    final record = rows(day).single;
    await store.updateTaskByReference(
        phone,
        phone.copyWith(
            description: 'Private note from phone\n${phone.description}'));
    await store.localWebEdit(day, phone.id, record['revision'], day, 'Walk',
        phone.category, phone.priority, 1430, active);
    final updated = store.findStoredTask(phone.id)!;
    expect(updated.description,
        'Private note from phone\nPrivate description\n⏰ Schedule Start: 23:50\n⏰ Schedule End: 00:25\n⏰ Schedule Bonus: 30');
    expect(updated.delegatedTo, phone.delegatedTo);
    expect(updated.urgent, isTrue);
    expect(updated.estimatedMinutes, 47);
    expect(updated.colorValue, phone.colorValue);
    expect(jsonEncode(store.localWebWeek(day)), isNot(contains('Private')));
    await store.localWebEdit(day, phone.id, rows(day).single['revision'], day,
        'Walk', 'Fitness', 'Low', null, active);
    final cleared = store.findStoredTask(phone.id)!;
    expect(cleared.hourSlot, isNull);
    expect(cleared.description, 'Private note from phone\nPrivate description');
    expect(rows(day).single['minute'], isNull);
  });

  test('a daily habit edits the series and checks only one occurrence',
      () async {
    await store.localWebAdd(day, 'Walk', 'Fitness', 'Medium', 330, active,
        routine: true);
    final record = rows(day).single;
    expect(record['frequency'], 'daily');
    final id = record['id'] as String;
    final original = store.findStoredTask(id)!;
    expect(original.description, contains('⏰ Schedule End: 06:00'));
    expect(original.description, contains('⏰ Schedule Bonus: 20'));
    final projected = rows(next).single;
    expect(projected['routine'], isTrue);
    expect(store.findStoredTask(projected['id']), isNull);
    await store.localWebComplete(day, id, true, active,
        revision: record['revision']);
    await store.localWebComplete(next, projected['id'], true, active,
        revision: projected['revision']);
    expect(rows(day).single['streak'], 1);
    expect(rows(next).single['streak'], 2);
    final completed = store.findStoredTask(id)!;
    await store.updateTaskByReference(
        completed,
        completed.copyWith(
            description: 'Private history\n${completed.description}'));
    final future = addCalendarDays(next, 2);
    final remote = rows(future).single;
    await store.localWebEdit(future, remote['id'], remote['revision'], future,
        'Run', 'Self-care', 'Medium', 372, active);
    for (final date in [day, next, future]) {
      final item = rows(date).single;
      expect(item['title'], 'Run');
      expect(item['category'], 'Self-care');
      expect(item['minute'], 372);
      expect(item['done'], date != future);
    }
    final first = store.findStoredTask(id)!;
    expect(first.dueDate, completed.dueDate);
    expect(first.recurringSeriesId, original.recurringSeriesId);
    expect(first.description, contains('Private history'));
    final second = store.findStoredTask(projected['id'])!;
    expect(second.description, isNot(contains('Private history')));
    expect(second.hourSlot, 6);
    await store.localWebComplete(next, second.id, false, active,
        revision: rows(next).single['revision']);
    expect(rows(next).single['done'], isFalse);
    expect(rows(day).single['done'], isTrue);
    await expectLater(
        store.localWebEdit(day, id, rows(day).single['revision'], next, 'Move',
            'Fitness', 'Medium', null, active),
        throwsStateError);
  });

  test('stale web changes queued behind a phone edit cannot overwrite it',
      () async {
    final original = Task(task: 'Phone edit', dueDate: day);
    await store.addTask(day, original);
    final record = rows(day).single;
    final phone = store.updateTaskByReference(
        original, original.copyWith(task: 'Changed on phone'));
    final edit = store.localWebEdit(day, original.id, record['revision'], next,
        'Web edit', 'Work', 'High', 123, active);
    final toggle = store.localWebComplete(day, original.id, true, active,
        revision: record['revision']);
    await Future.wait([
      expectLater(edit, throwsStateError),
      expectLater(toggle, throwsStateError),
    ]);
    expect(await phone, isTrue);
    final task = rows(day).single;
    expect(task['title'], 'Changed on phone');
    expect(task['done'], isFalse);
    expect(rows(next), isEmpty);
    await expectLater(
        store.localWebEdit(day, original.id, task['revision'], day, 'Late',
            'Work', 'Medium', null, () => false),
        throwsStateError);
    await store.saveInstruction(InstructionRule(
        id: 'rule',
        name: 'Private rules',
        createdAt: day,
        linkedTask: 'Changed on phone'));
    expect(rows(day).single['editLock'], isNotNull);
    await expectLater(
        store.localWebEdit(day, original.id, task['revision'], day, 'Unlink',
            'Work', 'Medium', null, active),
        throwsStateError);
    expect(rows(day).single['title'], 'Changed on phone');
  });

  test('completed tasks keep completion time and cannot move to a future day',
      () async {
    final task = Task(task: 'Existing', dueDate: day);
    await store.addTask(day, task);
    await store.setTaskOccurrenceCompleted(task, day, true);
    final revision = rows(day).single['revision'] as String;
    final stamp = store.findStoredTask(task.id)!.dueDate;
    await expectLater(
        store.localWebEdit(
            day,
            task.id,
            revision,
            addCalendarDays(DateTime.now(), 1),
            'Move',
            'Fitness',
            'High',
            120,
            active),
        throwsStateError);
    await store.localWebEdit(
        day, task.id, revision, day, 'Rename', 'Fitness', 'Medium', 90, active);
    expect(store.findStoredTask(task.id)?.dueDate, stamp);
    expect(rows(day).single['minute'], 90);
  });

  test('legacy habits keep separate series after a rename collision', () async {
    for (final title in ['Stretch', 'Read']) {
      await store.addTask(
          day,
          Task(
            task: title,
            dueDate: day,
            repeatTask: true,
            repeatFrequency: 'Daily',
            preserveLegacySeries: true,
          ));
    }
    final record = rows(day).singleWhere((row) => row['title'] == 'Stretch');
    final id = record['id'] as String;
    await store.localWebEdit(day, id, record['revision'], day, 'Read',
        'Personal', 'Medium', null, active);
    expect(rows(day), hasLength(2));
    expect(rows(next), hasLength(2));
    expect(store.findStoredTask(id)?.recurringSeriesId, isNotNull);
    await store.localWebComplete(day, id, true, active);
    expect(rows(day).where((row) => row['done'] as bool).single['id'], id);
  });
}
