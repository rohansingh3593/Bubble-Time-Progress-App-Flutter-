import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/screens/log_earn_view.dart';
import 'package:momentum/services/hive_service.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  testWidgets('Log & Earn keeps the date picker inside its supported range',
      (tester) async {
    final directory = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('log_earn_dates_')))!;
    final storage = HiveService.forTesting(
        boxName: 'log_earn_dates', apiBaseUrl: '', webSocketUrl: '');
    await tester.runAsync(() async {
      Hive.init(directory.path);
      await storage.init();
    });
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    await tester
        .pumpWidget(MaterialApp(home: LogEarnView(hiveService: storage)));
    await tester.pumpAndSettle();

    final calendar = find.byIcon(Icons.calendar_month_rounded);
    await tapVisible(tester, calendar);
    await tapVisible(tester, find.byTooltip('Switch to input'));
    await tester.enterText(find.byType(TextFormField), '01/01/2000');
    await tapVisible(tester, find.text('OK'));

    final previous = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Previous day');
    await tester.tap(previous);
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(previous).onPressed, isNull);
    await tapVisible(tester, calendar);
    expect(find.byType(DatePickerDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('batch completion retains earlier work when review is canceled',
      (tester) async {
    final directory = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('log_earn_qa_')))!;
    final storage = (await tester.runAsync(() async => _LogEarnStorage()))!;
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    final today = DateUtils.dateOnly(DateTime.now());
    final first = Task(
        task: 'Alpha planning',
        dueDate: today,
        estimatedMinutes: 30,
        hourSlot: 8);
    final reviewed = Task(
      task: 'Beta checklist',
      dueDate: today,
      description: 'Keep release notes',
      estimatedMinutes: 30,
      hourSlot: 9,
    );
    final canceled =
        Task(task: 'Canceled optional', dueDate: today, status: 'Cancelled');
    const option = InstructionOption(
        id: 'checked',
        name: 'Verification',
        emoji: '🔎',
        bonusPoints: 8,
        pointsEarned: 3);
    await tester.runAsync(() async {
      Hive.init(directory.path);
      await storage.init();
      for (final task in [first, reviewed, canceled]) {
        await storage.addTask(today, task);
      }
      await storage.saveInstruction(InstructionRule(
          id: 'beta-check',
          name: 'Verify changes',
          linkedTask: reviewed.task,
          createdAt: today,
          options: const [option]));
      await storage.saveInstruction(InstructionRule(
          id: 'legacy-check',
          name: 'Confirm owner',
          linkedTask: reviewed.task,
          createdAt: today));
    });

    Future<void> tapReal(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pump();
      await tester.runAsync(() => tester.tap(target.hitTestable()));
      await tester.pumpAndSettle();
    }

    Finder bulk(int count) =>
        find.widgetWithText(FilledButton, 'Complete selected ($count)');
    final approve = find.widgetWithText(FilledButton, 'Complete selected');
    final review = find.widgetWithText(ElevatedButton, 'Save & Finish');

    await tester
        .pumpWidget(MaterialApp(home: LogEarnView(hiveService: storage)));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Rewards and streak'));
    expect(find.text('Reward budget (INR)'), findsOneWidget);
    await tapVisible(tester, find.text('Select all'));
    expect(bulk(2), findsOneWidget);
    await tapReal(bulk(2));
    expect(find.text('Complete 2 tasks?'), findsOneWidget);
    await tapAndWaitForHive(tester, approve, () => tester.any(review),
        expected:
            'The first task completes before the second task is reviewed');
    expect(storage.findStoredTask(first.id)!.done, isTrue);
    expect(storage.findStoredTask(reviewed.id)!.done, isFalse);
    await tapAndWaitForHive(
        tester,
        find.widgetWithText(TextButton, 'Cancel'),
        () =>
            tester.any(bulk(1)) &&
            tester.widget<FilledButton>(bulk(1)).onPressed != null,
        expected:
            'Cancel stops the batch and leaves only one eligible selection');
    expect(storage.findStoredTask(canceled.id)!.status, 'Cancelled');
    expect(storage.getInstructions().every((rule) => rule.history.isEmpty),
        isTrue);

    await tapReal(bulk(1));
    await tapAndWaitForHive(tester, approve, () => tester.any(review),
        expected: 'The remaining task can be reviewed again');
    final selected = find.widgetWithText(CheckboxListTile, option.displayLabel);
    await tapVisible(tester, selected);
    await tapVisible(tester, selected);
    expect(tester.widget<CheckboxListTile>(selected).value, isFalse);
    await tapVisible(tester, selected);
    await tapVisible(tester, find.text('Instruction followed'));
    await tapAndWaitForHive(
        tester,
        review,
        () => tester
            .any(find.textContaining('Could not save instruction review')),
        expected: 'A write failure leaves the review open');
    expect(storage.findStoredTask(reviewed.id)!.done, isFalse);
    expect(tester.widget<CheckboxListTile>(selected).value, isTrue);
    await tapAndWaitForHive(tester, review, () => storage.completedWrites == 2,
        expected: 'Retry commits the final task and its reviewed points');
    expect(storage.findStoredTask(reviewed.id)!.done, isTrue);
    final instruction = storage
        .getInstructions()
        .singleWhere((rule) => rule.id == 'beta-check');
    expect(instruction.history.single.bonusPoints, 8);
    expect(instruction.history.single.selectedOptions.single.id, option.id);
    await tapVisible(tester, find.text('Beta checklist'));
    expect(find.text('Instruction bonus: +8'), findsOneWidget);
    expect(find.text('Keep release notes'), findsOneWidget);
    await tapVisible(tester, find.text('Close'));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}

class _LogEarnStorage extends HiveService {
  _LogEarnStorage()
      : super.forTesting(
            boxName: 'log_earn_qa', apiBaseUrl: '', webSocketUrl: '');

  var failNextReview = true;
  var completedWrites = 0;

  @override
  Future<void> updateInstructionStatus(
      InstructionRule instruction, DateTime date, String status,
      {String note = '',
      InstructionLevel? level,
      InstructionOption? option,
      List<InstructionOption> options = const []}) async {
    if (failNextReview) {
      failNextReview = false;
      throw const FileSystemException('Fixture instruction write failed');
    }
    await super.updateInstructionStatus(instruction, date, status,
        note: note, level: level, option: option, options: options);
  }

  @override
  Future<void> setTaskOccurrenceCompleted(
      Task source, DateTime occurrenceDate, bool completed) async {
    await super.setTaskOccurrenceCompleted(source, occurrenceDate, completed);
    completedWrites++;
  }
}
