import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/main.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/magic_focus_checkpoint.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/magic_todo/magic_focus_screen.dart';
import 'package:momentum/screens/magic_todo/magic_todo_checklist.dart';
import 'package:momentum/services/hive_service.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  late _ChecklistStorage storage;
  late Directory directory;
  late DateTime today;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('magic_checklist_');
    Hive.init(directory.path);
    storage = _ChecklistStorage();
    await storage.init();
    today = DateUtils.dateOnly(DateTime.now());
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> launch(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester
        .pumpWidget(MaterialApp(home: MainScreen(hiveService: storage)));
    await tester.pumpAndSettle();
  }

  testWidgets('reopens a saved checklist and copies its nested export',
      (tester) async {
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final task = Task(
      id: 'export-fixture',
      task: 'Review Export Fixture',
      dueDate: today,
      steps: [
        TaskStep(id: 'export-parent', name: 'Review folder'),
        TaskStep(
            id: 'export-draft',
            parentId: 'export-parent',
            name: 'Keep draft',
            status: 'Completed'),
        TaskStep(
            id: 'export-next',
            parentId: 'export-parent',
            name: 'Check deadline'),
      ],
    );
    await tester.runAsync(() async {
      await storage.addTask(today, task);
      await Hive.close();
      storage = _ChecklistStorage();
      await storage.init();
    });
    await launch(tester);
    await tapVisible(tester, find.text('1 of 2 subtasks'));
    await tapVisible(
        tester, find.widgetWithText(TextButton, 'Export checklist'));
    expect(find.text('Markdown'), findsOneWidget);
    await tapVisible(tester, find.text('Copy checklist'));
    expect(copied, contains('    - [ ] Review folder\n'));
    expect(copied, contains('        - [x] Keep draft\n'));
    expect(copied, contains('        - [ ] Check deadline\n'));
    expect(find.text('Checklist copied.'), findsOneWidget);
    await tapVisible(tester, find.text('Close'));
    expect(find.text('1 of 2 subtasks complete'), findsOneWidget);
    expect(storage.findStoredTask(task.id)!.steps![1].isCompleted, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'saved checklist retries a failed leaf update and reviews completion',
      (tester) async {
    final task = Task(
      id: 'checklist-task',
      task: 'Close Release Checklist',
      dueDate: today,
      magicEstimate: const TaskEstimate(
        low: 8,
        likely: 12,
        high: 20,
        assumptions: 'A build is ready',
        uncertainty: 'Review takes variable time',
        overridden: true,
      ),
      steps: [
        TaskStep(
            id: 'group',
            name: 'Verify release',
            description: 'Review evidence'),
        TaskStep(
            id: 'leaf',
            parentId: 'group',
            name: 'Read the test report',
            minutes: 12),
        TaskStep(
            id: 'cancelled',
            parentId: 'group',
            name: 'Review old build',
            status: 'Cancelled'),
      ],
    );
    const option = InstructionOption(
      id: 'signoff',
      name: 'QA sign-off filed',
      bonusPoints: 20,
      pointsEarned: 0,
      emoji: '',
    );
    await tester.runAsync(() async {
      await storage.addTask(today, task);
      await storage.saveInstruction(InstructionRule(
        id: 'review',
        name: 'Release sign-off',
        linkedTask: task.task,
        createdAt: today,
        options: const [option],
      ));
    });
    await launch(tester);
    await tapVisible(tester, find.text('0 of 1 subtask'));
    expect(find.byType(MagicTodoChecklist), findsOneWidget);
    expect(find.text('0 of 1 subtask complete'), findsOneWidget);
    expect(find.text('A build is ready'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Verify release'), findsOneWidget);
    expect(
        find.widgetWithText(CheckboxListTile, 'Verify release'), findsNothing);
    expect(
        tester
            .widget<CheckboxListTile>(find.byKey(const ValueKey('cancelled')))
            .onChanged,
        isNull);
    final complete = find.widgetWithText(FilledButton, 'Complete task');
    expect(tester.widget<FilledButton>(complete).onPressed, isNull);

    final leaf = find.byKey(const ValueKey('leaf'));
    storage.failNextStep = true;
    await tapAndWaitForHive(tester, leaf,
        () => tester.any(find.textContaining('Could not save this update')),
        expected: 'The failed update shows a retryable storage error');
    expect(tester.widget<CheckboxListTile>(leaf).value, isFalse);
    expect(storage.findStoredTask(task.id)!.steps![1].isCompleted, isFalse);
    await tapAndWaitForHive(
        tester,
        leaf,
        () =>
            tester.any(find.text('1 of 1 subtask complete')) &&
            tester.widget<FilledButton>(complete).onPressed != null,
        expected: 'A successful retry completes the same leaf');
    expect(storage.findStoredTask(task.id)!.steps!.map((step) => step.id),
        ['group', 'leaf', 'cancelled']);
    expect(storage.findStoredTask(task.id)!.done, isFalse);

    final review = find.text('Select everything followed:');
    Future<void> openReview() async {
      await tester.ensureVisible(complete);
      await tester.pump();
      await tester.runAsync(() => tester.tap(complete.hitTestable()));
      await tester.pump();
      // The checklist shows an indeterminate save indicator behind the review.
      await tester.pump(const Duration(milliseconds: 350));
      expect(review, findsOneWidget);
    }

    await openReview();
    await tapAndWaitForHive(
        tester,
        find.text('Cancel'),
        () =>
            !tester.any(review) &&
            tester.widget<FilledButton>(complete).onPressed != null,
        expected: 'Cancelling review leaves the task eligible to finish later');
    expect(storage.getInstructions().single.history, isEmpty);
    expect(storage.findStoredTask(task.id)!.done, isFalse);
    await openReview();
    await tester.tap(find.widgetWithText(CheckboxListTile, option.name));
    await tester.pump();
    final reopen = find.widgetWithText(FilledButton, 'Reopen task');
    await tapAndWaitForHive(
        tester,
        find.text('Save & Finish'),
        () =>
            storage.findStoredTask(task.id)!.done &&
            tester.any(reopen) &&
            tester.widget<FilledButton>(reopen).onPressed != null,
        expected:
            'Review persists before the checklist becomes a completed task');
    final reviewed = storage.getInstructions().single.history.single;
    expect(reviewed.selectedOptions.single.id, option.id);
    expect(reviewed.bonusPoints, 20);
    await tapAndWaitForHive(
        tester,
        reopen,
        () =>
            !storage.findStoredTask(task.id)!.done &&
            tester.any(complete) &&
            tester.widget<FilledButton>(complete).onPressed != null,
        expected: 'Reopening preserves checked steps on the same task');
    expect(tester.widget<CheckboxListTile>(leaf).value, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('focus conflict can resume the saved step or replace the session',
      (tester) async {
    final first = Task(
      id: 'prior-task',
      task: 'Assemble Release Evidence',
      dueDate: today,
      steps: [
        TaskStep(id: 'skip', name: 'Optional evidence'),
        TaskStep(id: 'review', name: 'Review evidence', minutes: 3),
        TaskStep(id: 'attach', name: 'Attach proof', minutes: 5),
      ],
    );
    final next = Task(
      id: 'next-task',
      task: 'Send Release Brief',
      dueDate: today,
      steps: [TaskStep(id: 'send', name: 'Send the briefing', minutes: 4)],
    );
    const previous = MagicFocusCheckpoint(
      sessionId: 'prior-session',
      taskId: 'prior-task',
      itemId: 'attach',
      elapsedSeconds: 40,
      skippedIds: ['skip'],
    );
    await tester.runAsync(() async {
      await storage.addTask(today, first);
      await storage.addTask(today, next);
      await storage.saveMagicFocus(previous, expectedSessionId: null);
    });
    await launch(tester);
    await tapVisible(tester, find.text('0 of 1 subtask'));
    final conflict = find.text('A focus session is saved');
    Future<void> openConflict() => tapAndWaitForHive(tester,
        find.widgetWithText(TextButton, 'Focus'), () => tester.any(conflict),
        expected:
            'A different task with a saved focus session prompts before replacing it');

    await openConflict();
    await tapAndWaitForHive(
        tester, find.text('Cancel'), () => !tester.any(conflict),
        expected: 'Cancelling keeps the original session');
    expect(storage.magicFocusCheckpoint!.toMap(), previous.toMap());
    await openConflict();
    await tapAndWaitForHive(tester, find.text('Resume saved session'),
        () => tester.any(find.byType(MagicFocusScreen)),
        expected:
            'Resume opens the original task rather than the selected task');
    expect(find.text('04:20'), findsOneWidget);
    expect(find.text('Attach proof'), findsWidgets);
    expect(find.text('1 skipped'), findsOneWidget);
    expect(storage.magicFocusCheckpoint!.sessionId, previous.sessionId);
    await tapAndWaitForHive(
        tester,
        find.text('Finish step'),
        () =>
            tester.any(find.text('03:00')) &&
            storage.magicFocusCheckpoint?.itemId == 'review',
        expected: 'Finishing the resumed step advances the original session');
    expect(
        storage
            .findStoredTask(first.id)!
            .steps!
            .singleWhere((step) => step.id == 'attach')
            .isCompleted,
        isTrue);
    expect(storage.findStoredTask(next.id)!.steps!.single.isCompleted, isFalse);
    await tapAndWaitForHive(tester, find.byTooltip('Back'),
        () => tester.any(find.text('Save and exit')),
        expected:
            'Leaving Focus prompts before clearing or saving the session');
    await tapAndWaitForHive(tester, find.text('Save and exit'),
        () => !tester.any(find.byType(MagicFocusScreen)),
        expected: 'Saving returns to the selected task checklist');

    await openConflict();
    await tapAndWaitForHive(
        tester,
        find.text('Replace session'),
        () =>
            tester.any(find.byType(MagicFocusScreen)) &&
            storage.magicFocusCheckpoint?.itemId == 'send',
        expected: 'Replacement starts the selected task with a new session');
    final replacement = storage.magicFocusCheckpoint!;
    expect(replacement.taskId, next.id);
    expect(replacement.sessionId, isNot(previous.sessionId));
    expect(replacement.skippedIds, isEmpty);
    expect(replacement.elapsedSeconds, 0);
    expect(find.text('04:00'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _ChecklistStorage extends HiveService {
  _ChecklistStorage()
      : super.forTesting(
          boxName: 'magic_checklist_test',
          apiBaseUrl: 'http://localhost:1',
          webSocketUrl: 'ws://localhost:1',
        );

  bool failNextStep = false;

  @override
  Future<void> setTaskStepCompleted(
    Task task,
    String stepId,
    bool completed, {
    int? actualMinutes,
    TaskStep? expectedStep,
  }) async {
    if (failNextStep) {
      failNextStep = false;
      throw StateError('Simulated checklist write failure');
    }
    await super.setTaskStepCompleted(
      task,
      stepId,
      completed,
      actualMinutes: actualMinutes,
      expectedStep: expectedStep,
    );
  }
}
