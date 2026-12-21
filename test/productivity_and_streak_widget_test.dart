import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/journey_entry.dart';
import 'package:momentum/models/reward_money.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/screens/day_view.dart';
import 'package:momentum/screens/productivity_timeline_view.dart';
import 'package:momentum/screens/streak_view.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/task_row.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  late _ObservedHiveService service;
  late Directory directory;
  late DateTime today;

  setUp(() async {
    today = DateUtils.dateOnly(DateTime.now());
    directory = await Directory.systemTemp.createTemp('momentum_progress_qa_');
    Hive.init(directory.path);
    service = _ObservedHiveService();
    await service.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> open(WidgetTester tester, Widget screen,
      {double width = 900}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 960);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: screen));
    await tester.pumpAndSettle();
  }

  Future<void> tapBelow(WidgetTester tester, Finder target) async {
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(target, 360,
          scrollable: find.byType(Scrollable).first, maxScrolls: 25);
    }
    await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
    await tester.pump();
    await tester.runAsync(() => tester.tap(target.hitTestable()));
    await tester.pumpAndSettle();
  }

  Task doneTask(String title, DateTime date, {bool routine = false}) => Task(
        task: title,
        dueDate: date,
        done: true,
        status: 'Completed',
        important: true,
        urgent: true,
        estimatedMinutes: 120,
        repeatTask: routine,
        repeatFrequency: routine ? 'Daily' : null,
      );

  testWidgets(
      'progress ranges and daily details reflect persisted point events',
      (tester) async {
    final older = DateTime(today.year, today.month, today.day - 8);
    final beyondYear = DateTime(today.year, today.month, today.day - 370);
    await tester.runAsync(() async {
      for (final task in [
        doneTask('Prepare launch', today),
        doneTask('Daily review', today, routine: true),
        doneTask('Review estimates', older),
        doneTask('Earlier milestone', beyondYear),
      ]) {
        await service.addTask(task.dueDate, task);
      }
    });
    final todaySnapshot = service.getProductivitySnapshotForDate(today);
    expect(todaySnapshot.completedTaskNames, contains('Prepare launch'));
    expect(todaySnapshot.pointEvents, isNotEmpty);

    await open(tester, ProductivityTimelineView(hiveService: service));
    expect(find.text('2 recorded days'), findsOneWidget);
    for (final range in [
      ('Last 7 days', '1 recorded day'),
      ('Last 90 days', '2 recorded days'),
      ('Last year', '2 recorded days'),
      ('All time', '3 recorded days'),
    ]) {
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(range.$1).last);
      await tester.pumpAndSettle();
      expect(find.text(range.$2), findsOneWidget);
    }
    await tapVisible(tester, find.text('View chart values'));
    expect(find.text('3 recorded days'), findsOneWidget);
    final details = find.byType(AlertDialog);
    final chartValues = find.widgetWithText(ExpansionTile, 'View chart values');
    final dailyValue = find.descendant(
        of: chartValues, matching: find.byIcon(Icons.chevron_right));
    await tapBelow(tester, dailyValue.first);
    expect(
        find.descendant(
            of: details, matching: find.textContaining('Earlier milestone')),
        findsWidgets);
    await tapVisible(tester, find.text('Close'));
    await tapVisible(tester, find.text('View chart values'));
    await tester.scrollUntilVisible(
        find.text('Daily Productivity Journal'), 360,
        scrollable: find.byType(Scrollable).first);
    await tapBelow(
        tester,
        find
            .ancestor(
              of: find.textContaining('Points: '),
              matching: find.byType(ListTile),
            )
            .first);
    expect(find.descendant(of: details, matching: find.text('Points history')),
        findsOneWidget);
    expect(
        find.descendant(
            of: details, matching: find.textContaining('Prepare launch')),
        findsWidgets);
    await tapVisible(tester, find.text('Close'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('reward budget validates spending and discards canceled edits',
      (tester) async {
    await tester.runAsync(() async {
      await service.addTask(today, doneTask('Earn the reward', today));
      await service.saveRewardGoal(RewardGoal(
          id: 'field-guide',
          name: 'Field guide',
          targetAmountRupees: 5,
          createdAt: today));
    });
    final available = service.getRewardMoneySummary().availableRupees;
    expect(available, greaterThan(2));
    await open(tester, ProductivityTimelineView(hiveService: service));
    await tapBelow(tester, find.text('Profile, photos and reward budget'));
    await tapBelow(tester, find.text('Record spending'));
    final dialog = find.byType(AlertDialog);
    final fields =
        find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.enterText(fields.at(0), '0');
    await tester.tap(find.text('Save spending'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a whole amount greater than zero'), findsOneWidget);
    expect(find.text('Enter a reason'), findsOneWidget);
    await tester.enterText(fields.at(0), '${available + 1}');
    await tester.enterText(fields.at(1), 'Coffee');
    await tester.tap(find.text('Save spending'));
    await tester.pumpAndSettle();
    expect(find.text('Amount exceeds your available reward budget'),
        findsOneWidget);
    expect(service.getRewardLedgerEntries(), isEmpty);

    await tester.enterText(fields.at(0), '1');
    await tapVisible(tester, find.text('Cancel'));
    expect(dialog, findsNothing);
    expect(service.getRewardMoneySummary().availableRupees, available);

    await tapBelow(tester, find.widgetWithText(TextButton, 'Edit'));
    expect(find.text('Edit Reward Goal'), findsOneWidget);
    await tester.enterText(fields.at(0), 'Canceled name');
    await tapVisible(tester, find.text('Cancel'));
    expect(service.getRewardGoals().single.name, 'Field guide');

    final fund = find.widgetWithText(ElevatedButton, 'Add ₹');
    await tapBelow(tester, fund);
    await tester.enterText(fields.at(0), '1');
    await tester.enterText(fields.at(1), 'Canceled funding');
    await tapVisible(tester, find.text('Cancel'));
    expect(service.getRewardLedgerEntries(), isEmpty);
    expect(service.getRewardGoals().single.remainingAmountRupees, 5);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('failed reward goal save retains input and retries the same ID',
      (tester) async {
    await open(tester, ProductivityTimelineView(hiveService: service));
    await tapBelow(tester, find.text('Profile, photos and reward budget'));
    await tapBelow(tester, find.text('Add Goal'));
    final dialog = find.byType(AlertDialog);
    final fields =
        find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.enterText(fields.at(0), 'Synthetic reward');
    await tester.enterText(fields.at(1), '25');
    service.failNextGoalSave = true;
    final save = find.widgetWithText(ElevatedButton, 'Save Goal');
    await tapAndWaitForHive(tester, save, () => service.goalSaveIds.isNotEmpty,
        expected: 'The failing write was attempted');
    expect(dialog, findsOneWidget);
    expect(service.getRewardGoals(), isEmpty);
    expect(tester.widget<TextField>(fields.at(0)).controller!.text,
        'Synthetic reward');
    expect(find.text('Could not save the goal. Please retry.'), findsOneWidget);
    await tapAndWaitForHive(tester, save,
        () => service.getRewardGoals().length == 1 && !tester.any(dialog),
        expected: 'The retained draft can be saved');
    expect(service.goalSaveIds, hasLength(2));
    expect(service.goalSaveIds.toSet(), hasLength(1));
    expect(service.getRewardGoals().single.name, 'Synthetic reward');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('repeating reward ledger operations debits each intent once', () async {
    await service.addTask(today, doneTask('Earn fixture rewards', today));
    final goal = RewardGoal(
      id: 'fixture-fund-goal',
      name: 'Fixture reward',
      targetAmountRupees: 5,
      createdAt: today,
    );
    await service.saveRewardGoal(goal);
    for (var attempt = 0; attempt < 2; attempt++) {
      await service.withdrawRewardMoney(
          amountRupees: 1, reason: 'Fixture', operationId: 'fixture-withdraw');
      await service.fundRewardGoal(
          goal: goal, amountRupees: 1, operationId: 'fixture-fund');
    }
    expect(service.getRewardLedgerEntries().map((entry) => entry.id),
        unorderedEquals(['fixture-withdraw', 'fixture-fund']));
    expect(service.getRewardGoals().single.savedAmountRupees, 1);
  });

  testWidgets('progress counts follow the selected calendar period',
      (tester) async {
    final previousYear = DateTime(today.year - 1, 12, 31);
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    await tester.runAsync(() async {
      await service.addTask(today, doneTask('Tidy desk', today, routine: true));
      await service.addTask(today, doneTask('Fix report', today));
      await service.addTask(today,
          Task(task: 'Draft report', dueDate: today, status: 'In Progress'));
      await service.addTask(tomorrow, doneTask('Future routine', tomorrow));
      await service.addTask(
          previousYear, doneTask('Year-end review', previousYear));
      await service.saveInstruction(InstructionRule(
          id: 'morning-review',
          name: 'Morning review',
          createdAt: previousYear,
          history: [
            InstructionHistoryEntry(
                date: today, status: InstructionHistoryEntry.statusFollowed),
            InstructionHistoryEntry(
                date: tomorrow, status: InstructionHistoryEntry.statusFollowed),
            InstructionHistoryEntry(
                date: previousYear,
                status: InstructionHistoryEntry.statusMissed),
          ]));
    });

    await open(tester, ProductivityTimelineView(hiveService: service),
        width: 390);
    for (final period in ['Daily', 'Weekly', 'Monthly', 'Yearly']) {
      final chip = find.widgetWithText(ChoiceChip, period);
      await tapBelow(tester, chip);
      expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
      final expected = period == 'Weekly' &&
              today.weekday != DateTime.monday &&
              today.difference(previousYear).inDays < today.weekday
          ? ['1 · 25%', '2 · 50%', '1 · 25%']
          : ['1 · 33%', '1 · 33%', '1 · 33%'];
      final categories = ['Routine tasks', 'Non-routine tasks', 'Instructions'];
      for (var index = 0; index < categories.length; index++) {
        final legend = find
            .ancestor(
                of: find.text(categories[index]), matching: find.byType(Row))
            .first;
        expect(
            find.descendant(of: legend, matching: find.text(expected[index])),
            findsOneWidget,
            reason:
                '$period ${categories[index]} counts only completed work in range');
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('streak completion is locked and history retains a habit note',
      (tester) async {
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final routine = doneTask('Read a chapter', yesterday, routine: true);
    await tester.runAsync(() async {
      await service.addTask(yesterday, routine);
      await service.addTask(
          today,
          routine.copyWith(
              dueDate: today,
              done: false,
              status: 'Not Started',
              newOccurrence: true));
      await service.addTask(today, doneTask('Finish chapter outline', today));
      await service.saveInstruction(InstructionRule(
          id: 'review-desk',
          name: 'Reset desk',
          createdAt: yesterday,
          history: [
            InstructionHistoryEntry(
                date: yesterday,
                status: InstructionHistoryEntry.statusFollowed),
            InstructionHistoryEntry(
                date: today, status: InstructionHistoryEntry.statusMissed),
          ]));
    });
    Task todayRoutine() => service.getTasksForDate(today).singleWhere(
        (task) => task.recurringSeriesId == routine.recurringSeriesId);
    expect(todayRoutine().done, isFalse);

    await open(tester, StreakView(hiveService: service), width: 390);
    expect(find.text('Reset Desk'), findsOneWidget);
    final habit = find
        .ancestor(
            of: find.text('Read a chapter').last,
            matching: find.byType(InkWell))
        .first;
    Finder habitAction(String label) => find.descendant(
        of: habit, matching: find.widgetWithText(OutlinedButton, label));
    final completed = habitAction('Completed');
    await tapAndWaitForHive(tester, completed,
        () => service.taskUpdates == 1 && todayRoutine().done,
        expected: 'Completion updates the current habit occurrence');
    await tapVisible(tester, habitAction('Missed'));
    expect(find.textContaining('already completed for today'), findsOneWidget);
    expect(todayRoutine().status, 'Completed');

    await tapVisible(tester, find.byTooltip('Read a chapter'));
    expect(find.widgetWithText(AppBar, 'Read A Chapter'), findsOneWidget);
    await tapBelow(tester, find.byTooltip('Previous month'));
    await tapVisible(tester, find.byTooltip('Next month'));
    await tapBelow(tester, find.text('Add Note'));
    await tester.enterText(
        find.byType(TextField), 'Reviewed the first chapter.');
    await tapAndWaitForHive(
        tester,
        find.text('Save'),
        () =>
            service.journeySaves == 1 &&
            service.getAllJourneyEntries().any((entry) =>
                entry.relatedTaskName?.toLowerCase() == 'read a chapter'),
        expected: 'Saving the note creates a habit-linked journey entry');
    expect(
        service.getAllJourneyEntries().any((entry) =>
            entry.relatedTaskName?.toLowerCase() == 'read a chapter' &&
            entry.description == 'Reviewed the first chapter.'),
        isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('resizing an overlapping Day schedule preserves task identity',
      (tester) async {
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    final primary = Task(
      task: 'Focus block',
      dueDate: tomorrow.add(const Duration(hours: 9)),
      description: 'Bring the draft\n'
          '⏰ Schedule Start: 09:00\n⏰ Schedule End: 11:00',
      estimatedMinutes: 120,
    );
    final overlap = Task(
      task: 'Quick review',
      dueDate: tomorrow.add(const Duration(hours: 9, minutes: 30)),
      description: '⏰ Schedule Start: 09:30\n⏰ Schedule End: 10:00',
      estimatedMinutes: 30,
    );
    await tester.runAsync(() async {
      for (final task in [primary, overlap]) {
        await service.addTask(task.dueDate, task);
      }
      await service.addTask(
          tomorrow, Task(task: 'Unscheduled notes', dueDate: tomorrow));
    });
    Task saved(Task task) => service
        .getTasksForDate(tomorrow)
        .singleWhere((entry) => entry.id == task.id);
    await open(tester, DayView(initialDate: tomorrow, hiveService: service));
    await tapVisible(tester, find.text('Schedule'));
    expect(find.text('Pending Tasks (Not Scheduled)'), findsOneWidget);
    expect(find.text('Quick Review • Upcoming'), findsOneWidget);
    expect(find.text('9 AM - 11 AM'), findsOneWidget);

    await tapVisible(tester, find.text('Edit time'));
    expect(find.byType(TimePickerDialog), findsOneWidget);
    await tapVisible(tester, find.text('Cancel', findRichText: true));
    expect(saved(primary).estimatedMinutes, 120);

    await tapAndWaitForHive(
        tester,
        find.byIcon(Icons.remove_circle_outline),
        () =>
            service.taskUpdates == 1 && saved(primary).estimatedMinutes == 105,
        expected:
            'The shorter focus block is stored in the original date bucket');
    expect(saved(primary).dueDate, primary.dueDate);
    expect(saved(primary).description, startsWith('Bring the draft\n'));
    expect(saved(primary).description, contains('⏰ Schedule End: 10:45'));
    expect(saved(overlap).estimatedMinutes, 30);
    expect(saved(overlap).dueDate, overlap.dueDate);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('Day metrics use completed time from the selected date',
      (tester) async {
    final past = DateTime(today.year, today.month, today.day - 4);
    await tester.runAsync(() async {
      for (final work in [
        ('Resolve issue', true, true, 60),
        ('Plan project', true, false, 60),
        ('Triage requests', false, true, 60),
        ('Sort archives', false, false, 120),
      ]) {
        await service.addTask(
            past,
            Task(
                task: work.$1,
                dueDate: past,
                done: true,
                status: 'Completed',
                important: work.$2,
                urgent: work.$3,
                estimatedMinutes: work.$4));
      }
      await service.addTask(past,
          Task(task: 'Still pending', dueDate: past, estimatedMinutes: 600));
    });

    await open(tester, DayView(initialDate: past, hiveService: service));
    await tapVisible(tester, find.text('Time overview and metrics'));
    expect(find.text('Total hours recorded: 5.0'), findsOneWidget);
    expect(find.text('250 / 1600'), findsOneWidget);
    expect(find.text('3.0 hrs'), findsOneWidget);
    expect(find.text('40% share'), findsOneWidget);
    expect(find.textContaining('Keep low-priority work below one hour'),
        findsOneWidget);
    await tapVisible(tester, find.byTooltip('Previous day'));
    expect(find.text('Total hours recorded: 0.0'), findsOneWidget);
    expect(find.text('0 / 1600'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  for (final markMissed in [false, true]) {
    testWidgets(
        markMissed
            ? 'switching a Day occurrence to missed clears staged instruction awards'
            : 'completing a Day occurrence records chosen instruction awards once',
        (tester) async {
      final task = Task(
          task: 'Practice piano',
          dueDate: today,
          repeatTask: true,
          repeatFrequency: 'Daily',
          estimatedMinutes: 30);
      final instruction = InstructionRule(
          id: 'piano-technique',
          name: 'Practice technique',
          linkedTask: task.task,
          createdAt: today,
          options: const [
            InstructionOption(
                id: 'scale', name: 'Scales', bonusPoints: 8, pointsEarned: 3),
            InstructionOption(
                id: 'tempo',
                name: 'Slow tempo',
                description: 'Use the metronome',
                bonusPoints: 12,
                pointsEarned: 5),
          ]);
      await tester.runAsync(() async {
        await service.addTask(today, task);
        await service.saveInstruction(instruction);
      });
      Task occurrence() => service
          .getTasksForDate(today)
          .singleWhere((item) => item.id == task.id);
      InstructionHistoryEntry entry() =>
          service.getInstructions().single.history.single;

      await open(tester, DayView(initialDate: today, hiveService: service));
      final row = find.descendant(
          of: find.widgetWithText(TaskRow, task.task),
          matching: find.text(task.task));
      await tapBelow(tester, row);
      final option = find.widgetWithText(CheckboxListTile, 'Scales +8 🥤');
      expect(tester.widget<CheckboxListTile>(option).onChanged, isNull);
      expect(
          tester
              .widget<ElevatedButton>(
                  find.widgetWithText(ElevatedButton, 'Save Occurrence'))
              .onPressed,
          isNull);
      await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Completed'));
      await tapVisible(tester, option);
      expect(tester.widget<CheckboxListTile>(option).value, isTrue);
      if (markMissed) {
        await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Missed'));
        expect(tester.widget<CheckboxListTile>(option).onChanged, isNull);
      } else {
        final tempo =
            find.widgetWithText(CheckboxListTile, 'Slow tempo +12 🥤');
        await tapVisible(tester, tempo);
        await tapVisible(tester, tempo);
        expect(tester.widget<CheckboxListTile>(tempo).value, isFalse);
      }
      await tapAndWaitForHive(
          tester,
          find.text('Save Occurrence'),
          () =>
              service.taskUpdates == 1 &&
              occurrence().status == (markMissed ? 'Missed' : 'Completed'),
          expected: 'The occurrence and its linked instruction are saved');
      expect(occurrence().done, !markMissed);
      expect(
          entry().status,
          markMissed
              ? InstructionHistoryEntry.statusMissed
              : InstructionHistoryEntry.statusFollowed);
      expect(entry().bonusPoints, markMissed ? 0 : 8);
      expect(entry().pointsEarned, markMissed ? 0 : 3);
      expect(entry().selectedOptions.map((option) => option.id),
          markMissed ? isEmpty : ['scale']);

      await tapVisible(tester, row);
      if (markMissed) {
        expect(find.textContaining('This occurrence is already updated'),
            findsOneWidget);
      } else {
        expect(find.text('Task completed'), findsOneWidget);
        expect(find.text('1 of 1 instructions followed'), findsOneWidget);
        expect(find.text('Selected: 🥤 Scales'), findsOneWidget);
      }
      await tapVisible(tester, find.text('Close'));
      expect(service.getInstructions().single.history, hasLength(1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}

// The stored row becomes visible before Hive finishes refreshing derived data.
class _ObservedHiveService extends HiveService {
  _ObservedHiveService()
      : super.forTesting(
          boxName: 'progress_qa',
          apiBaseUrl: 'https://example.invalid',
          webSocketUrl: 'wss://example.invalid/ws',
        );

  int taskUpdates = 0;
  int journeySaves = 0;
  bool failNextGoalSave = false;
  final goalSaveIds = <String>[];

  @override
  Future<void> saveRewardGoal(RewardGoal goal) async {
    goalSaveIds.add(goal.id);
    if (failNextGoalSave) {
      failNextGoalSave = false;
      throw const FileSystemException('Synthetic goal write failure');
    }
    await super.saveRewardGoal(goal);
  }

  @override
  Future<bool> updateTaskByReference(Task original, Task updated) async {
    final changed = await super.updateTaskByReference(original, updated);
    if (changed) taskUpdates++;
    return changed;
  }

  @override
  Future<void> saveJourneyEntry(JourneyEntry entry) async {
    await super.saveJourneyEntry(entry);
    journeySaves++;
  }
}
