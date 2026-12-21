import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/screens/home_views.dart';
import 'package:momentum/screens/day_view.dart';
import 'package:momentum/screens/task_screen.dart';
import 'package:momentum/screens/voice_tasks_screen.dart';
import 'package:momentum/widgets/quick_add_task_dialog.dart';
import 'package:momentum/widgets/task_row.dart';

import 'support/hive_widget_interaction.dart';

class _ObservedTaskStorage extends HiveService {
  _ObservedTaskStorage()
      : super.forTesting(boxName: 'tasksBox', apiBaseUrl: '', webSocketUrl: '');

  final saved = Completer<void>();

  @override
  Future<void> saveTaskChanges(Task original, Task updated) async {
    try {
      await super.saveTaskChanges(original, updated);
      saved.complete();
    } catch (error, stack) {
      saved.completeError(error, stack);
      rethrow;
    }
  }
}

void main() {
  final service = HiveService.instance;
  late Directory directory;
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    directory =
        await Directory.systemTemp.createTemp('momentum_task_usability_');
    Hive.init(directory.path);
    await service.init();
  });
  tearDown(() async {
    await TestWidgetsFlutterBinding.instance.runAsync(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
  });

  Future<void> mount(WidgetTester tester, Widget child,
      {double width = 390, double textScale = 1}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
                disableAnimations: true,
                alwaysUse24HourFormat: true,
                textScaler: TextScaler.linear(textScale)),
            child: child!),
        home: child));
    await tester.pumpAndSettle();
  }

  Future<void> editor(WidgetTester tester,
      {Task? initial, Future<void> Function(Task)? save}) async {
    await mount(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showTaskFormDialog(context,
                        date: DateTime.now(),
                        initialTask: initial,
                        actionLabel: 'Save task',
                        onSave: save),
                    child: const Text('Create')))));
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester, {String label = 'Save task'}) async {
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(ElevatedButton, label));
      await Future<void>.delayed(const Duration(milliseconds: 450));
    });
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  Task scheduled(String name, String start, {DateTime? date}) => Task(
      task: name,
      dueDate: date ?? DateTime.now(),
      hourSlot: int.parse(start.split(':').first),
      description:
          'Notes to keep\n⏰ Schedule Start: $start\n⏰ Schedule End: 10:20\n⏰ Schedule Bonus: 0');

  testWidgets('task search recovers at 320 pixels with 200 percent text',
      (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final task = Task(
        task: 'Review delivery plan',
        dueDate: today,
        description: 'Check the venue\n⏰ Schedule Start: 09:35',
        priority: 'High',
        category: 'Work',
        estimatedMinutes: 35);
    await tester.runAsync(() => service.addTask(today, task));
    await mount(tester, TaskScreen(date: today, hiveService: service),
        width: 320, textScale: 2);
    expect(
        find.textContaining('High priority • Work • 35 min'), findsOneWidget);

    expect(find.text('Check the venue'), findsOneWidget);
    expect(find.textContaining('Schedule Start:'), findsNothing);

    await tester.enterText(find.byType(TextField), 'unmatched search');
    await tester.pumpAndSettle();
    expect(find.text('No tasks match your search'), findsOneWidget);
    final clear = find.widgetWithText(OutlinedButton, 'Clear search');
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(find.text('Review delivery plan'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('task commands open the typed path without recording support',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await mount(tester, TaskScreen(date: DateTime.now(), hiveService: service));
    final command = find.byTooltip('Type a command');
    expect(command, findsOneWidget);
    expect(
        find.descendant(
            of: command, matching: find.byIcon(Icons.keyboard_outlined)),
        findsOneWidget);

    await tester.tap(command);
    await tester.pumpAndSettle();
    expect(find.byType(VoiceTasksScreen), findsOneWidget);
    await finish(tester);
  });

  testWidgets(
      'editing keeps precise schedule and duration; removing time clears it',
      (tester) async {
    final original = scheduled('Read API notes', '09:35');
    Task? result;
    await editor(tester,
        initial: original, save: (task) async => result = task);
    expect(find.text('Time: 09:35'), findsOneWidget);
    await save(tester);
    expect(result!.id, original.id);
    expect(result!.description, contains('Schedule Start: 09:35'));
    expect(result!.description, contains('Schedule End: 10:20'));
    expect(result!.description, contains('Notes to keep'));
    await editor(tester, initial: result, save: (task) async => result = task);
    await tester.tap(find.byTooltip('Remove time'));
    await save(tester);
    expect(result!.hourSlot, isNull);
    expect(result!.description, isNot(contains('Schedule Start:')));
    expect(service.getTaskScheduledStartMinutes(result!), isNull);
    await finish(tester);
  });

  testWidgets(
      'quick date and optional time persist the selected day and minutes',
      (tester) async {
    await editor(tester, save: (task) => service.addTask(task.dueDate, task));
    await tester.enterText(find.byType(TextField).first, 'Prepare API demo');
    await tester.tap(find.widgetWithText(ActionChip, 'Tomorrow'));
    await tester.tap(find.text('Add time (optional)'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.keyboard_outlined));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(0), '09');
    await tester.enterText(find.byType(TextFormField).at(1), '35');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await save(tester);
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final task = service
        .getTasksForDate(tomorrow)
        .singleWhere((t) => t.task == 'Prepare API demo');
    expect(task.dueDate.minute, 35);
    expect(service.getTaskScheduledStartMinutes(task), 575);
    await finish(tester);
  });

  testWidgets('retry after a partial save reuses the same task identity',
      (tester) async {
    final ids = <String>[];
    await editor(tester, save: (task) async {
      ids.add(task.id);
      await service.addTask(task.dueDate, task);
      if (ids.length == 1) throw StateError('post-write failure');
    });
    await tester.enterText(find.byType(TextField).first, 'One task only');
    final saveButton = find.widgetWithText(ElevatedButton, 'Save task');
    final saveError = find.textContaining('Could not save');
    await tapAndWaitForHive(tester, saveButton, () => tester.any(saveError),
        expected: 'The injected post-write failure is shown');
    expect(saveError, findsOneWidget);
    await tapAndWaitForHive(
        tester, saveButton, () => !tester.any(find.byType(AlertDialog)),
        expected: 'The editor closes after retrying the task save');
    expect(ids, hasLength(2));
    expect(ids[0], ids[1]);
    expect(
        service
            .getTasksForDate(DateTime.now())
            .where((t) => t.task == 'One task only'),
        hasLength(1));
    await finish(tester);
  });

  testWidgets('rapid submit starts one task save before the next frame',
      (tester) async {
    final pending = Completer<void>();
    var attempts = 0;
    await editor(tester, save: (_) {
      attempts++;
      return pending.future;
    });
    await tester.enterText(find.byType(TextField).first, 'Only once');
    final submit = tester
        .widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Save task'))
        .onPressed!;
    submit();
    submit();
    pending.complete();
    await tester.pumpAndSettle();

    expect(attempts, 1);
    await finish(tester);
  });

  testWidgets('a save finishing under another route keeps that route open',
      (tester) async {
    final pending = Completer<void>();
    await editor(tester, save: (_) => pending.future);
    await tester.enterText(find.byType(TextField).first, 'Keep navigation');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Save task'));
    final context = tester.element(find.text('Create', skipOffstage: false));
    final navigator = Navigator.of(context);
    unawaited(navigator.push<void>(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Another screen')))));
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();

    expect(find.text('Another screen'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await finish(tester);
  });

  testWidgets('task edit survives closed Hive storage and retries safely',
      (tester) async {
    final original = scheduled('Original task', '09:35');
    await tester.runAsync(() => service.addTask(original.dueDate, original));
    var failWrite = true;
    await editor(tester, initial: original, save: (task) async {
      if (!failWrite) return service.saveTaskChanges(original, task);
      failWrite = false;
      await Hive.box<List>('tasksBox').close();
      try {
        await service.saveTaskChanges(original, task);
      } finally {
        await service.init();
      }
    });
    await tester.enterText(find.byType(TextField).first, 'Edited task');

    final saveButton = find.widgetWithText(ElevatedButton, 'Save task');
    final saveError = find.textContaining('Could not save');
    await tapAndWaitForHive(tester, saveButton, () => tester.any(saveError),
        expected: 'The closed-storage save failure is shown');
    expect(find.text('Edited task'), findsOneWidget);
    expect(saveError, findsOneWidget);
    expect(find.text('Save task'), findsOneWidget);
    expect(service.findStoredTask(original.id)?.task, 'Original task');

    await tapAndWaitForHive(
        tester, saveButton, () => !tester.any(find.byType(AlertDialog)),
        expected: 'The editor closes after saving to reopened storage');
    expect(service.findStoredTask(original.id)?.task, 'Edited task');
    expect(
        service
            .getTasksForDate(original.dueDate)
            .where((task) => task.id == original.id),
        hasLength(1));
    await finish(tester);
  });

  testWidgets('a failed draft instruction can retry without resaving its task',
      (tester) async {
    var taskWrites = 0;
    await editor(tester, save: (task) async {
      taskWrites++;
      await service.addTask(task.dueDate, task);
      await Hive.box<List>('tasksBox').close();
    });
    await tester.enterText(find.byType(TextField).first, 'Task with steps');
    await tester.tap(find.text('Repeat and more options'));
    await tester.pumpAndSettle();
    final addInstruction = find.text('Add Instruction');
    await tester.ensureVisible(addInstruction);
    await tester.pumpAndSettle();
    await tester.tap(addInstruction);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Instruction Name'), 'First step');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Save'));
    await tester.pumpAndSettle();

    final saveError = find.textContaining('Task saved. Some instructions');
    await tapAndWaitForHive(
        tester,
        find.widgetWithText(ElevatedButton, 'Save task'),
        () => tester.any(saveError),
        expected: 'The instruction failure is shown after the task is saved');
    expect(saveError, findsOneWidget);
    await tester.runAsync(service.init);
    expect(
        service
            .getTasksForDate(DateTime.now())
            .where((task) => task.task == 'Task with steps'),
        hasLength(1));
    expect(service.getInstructions(), isEmpty);

    await tapAndWaitForHive(
        tester,
        find.widgetWithText(ElevatedButton, 'Retry instructions'),
        () => !tester.any(find.byType(AlertDialog)),
        expected: 'The editor closes after saving the remaining instructions');
    expect(taskWrites, 1);
    expect(service.getInstructions().single.name, 'First step');
    await finish(tester);
  });

  testWidgets('linked instruction save failure keeps its editor open for retry',
      (tester) async {
    final task = scheduled('Task with an instruction', '09:35');
    await tester.runAsync(() => service.addTask(task.dueDate, task));
    await editor(tester, initial: task);
    final addInstruction = find.text('Add Instruction');
    await tester.ensureVisible(addInstruction);
    await tester.pumpAndSettle();
    await tester.tap(addInstruction);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Instruction Name'), 'Keep this');
    await tester.runAsync(() => Hive.box<List>('tasksBox').close());
    try {
      await save(tester, label: 'Save');
      expect(find.text('Add Task Instruction'), findsOneWidget);
      expect(find.text('Keep this'), findsOneWidget);
      expect(find.textContaining('Could not save this instruction'),
          findsOneWidget);
    } finally {
      await tester.runAsync(service.init);
    }
    expect(service.getInstructions(), isEmpty);

    await save(tester, label: 'Save');
    expect(find.text('Add Task Instruction'), findsNothing);
    expect(service.getInstructions().single.name, 'Keep this');
    await finish(tester);
  });

  testWidgets('Today orders exact times and exposes overdue tasks for review',
      (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final earlier = scheduled('Earlier task', '09:10', date: today);
    final later = scheduled('Later task', '09:50', date: today);
    final overdue = Task(
        task: 'Carry forward',
        dueDate: today.subtract(const Duration(days: 2)));
    await tester.runAsync(() async {
      for (final task in [later, earlier, overdue]) {
        await service.addTask(task.dueDate, task);
      }
    });
    await mount(tester, TodayView(service: service));
    expect(tester.getTopLeft(find.text('Earlier task')).dy,
        lessThan(tester.getTopLeft(find.text('Later task')).dy));
    expect(find.text('Overdue (1)'), findsOneWidget);
    await tester.tap(find.text('Overdue (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Carry forward'), findsOneWidget);
    await finish(tester);
  });

  testWidgets(
      'move-to-today keeps identity and schedule and clears the overdue bucket',
      (tester) async {
    late _ObservedTaskStorage storage;
    final today = DateUtils.dateOnly(DateTime.now());
    final task = scheduled('Move this task', '09:35',
        date: today.subtract(const Duration(days: 1)));
    await tester.runAsync(() async {
      storage = _ObservedTaskStorage();
      await storage.init();
      await storage.addTask(task.dueDate, task);
    });
    await mount(
        tester,
        TaskScreen(
            date: today, hiveService: storage, initialFilter: 'Overdue'));
    await tester.runAsync(
        () => tester.tap(find.byTooltip('Actions for Move this task')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Move to today'));
      // The busy indicator continuously schedules frames until the Hive write
      // completes. Wait in real time before pumping the route animations.
      await storage.saved.future.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(find.byType(TaskRow), findsNothing);
    expect(storage.getTasksForDate(task.dueDate).where((t) => t.id == task.id),
        isEmpty);
    final moved =
        storage.getTasksForDate(today).singleWhere((t) => t.id == task.id);
    expect(moved.description, task.description);
    expect(storage.getTaskScheduledStartMinutes(moved), 575);
    await finish(tester);
  });

  testWidgets(
      'calendar edit retains input when its record can no longer be saved',
      (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final task = Task(task: 'Keep calendar edits', dueDate: today);
    await tester.runAsync(() => service.addTask(today, task));
    await mount(tester, DayView(hiveService: service, initialDate: today));
    await tester.tap(find.text('Keep calendar edits').first);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byType(TextField).first, 'Edited calendar task');
    await tester.runAsync(() async {
      await service.deleteTaskByReference(task);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Save Task'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Edited calendar task'), findsOneWidget);
    expect(find.textContaining('The task or subtask was removed or changed'),
        findsOneWidget);
    await finish(tester);
  });

  testWidgets('calendar editor deletion closes and Undo restores the same task',
      (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final task = Task(task: 'Recover calendar task', dueDate: today);
    await tester.runAsync(() => service.addTask(today, task));
    await mount(tester, DayView(hiveService: service, initialDate: today));
    await tester
        .runAsync(() => tester.tap(find.text('Recover calendar task').first));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('Delete Task')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await Future<void>.delayed(const Duration(milliseconds: 450));
    });
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(
        service.getTasksForDate(today).where((t) => t.id == task.id), isEmpty);
    await tester.runAsync(() async {
      await tester.tap(find.text('Undo'));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
    expect(service.getTasksForDate(today).where((t) => t.id == task.id),
        hasLength(1));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    await finish(tester);
  });
}
