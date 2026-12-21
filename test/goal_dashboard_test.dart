import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/productivity_snapshot.dart';
import 'package:momentum/models/reward_money.dart';
import 'package:momentum/screens/goal_dashboard_view.dart';
import 'package:momentum/services/hive_service.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  final storage = HiveService.instance;
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('goal_dashboard_');
    Hive.init(directory.path);
    await storage.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: GoalDashboardView(hiveService: storage),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('goal actions stay readable at 320 logical pixels and 200% text',
      (tester) async {
    const name = 'Restore The Family Garden Over Winter';
    await tester.runAsync(() => storage.saveRewardGoal(RewardGoal(
          id: 'garden',
          name: name,
          targetAmountRupees: 30,
          createdAt: DateTime.now(),
        )));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
        child: child!,
      ),
      home: GoalDashboardView(hiveService: storage),
    ));
    await tester.pumpAndSettle();
    final addMoney = find.widgetWithText(ElevatedButton, 'Add money');
    await tester.scrollUntilVisible(addMoney, 300);
    expect(find.text(name), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Edit'), findsOneWidget);
    expect(addMoney, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('goal form validates whole amounts and edits the existing goal',
      (tester) async {
    await mount(tester);
    await tapVisible(tester, find.text('Add Goal'));
    final saveButton = find.widgetWithText(ElevatedButton, 'Save Goal');
    final name = find.widgetWithText(TextFormField, 'Goal Name');
    final target = find.widgetWithText(TextFormField, 'Target Amount (₹)');
    final saved =
        find.widgetWithText(TextFormField, 'Current Saved Amount (₹)');

    await tester.enterText(target, '1.5');
    await tester.enterText(saved, '-1');
    await tapVisible(tester, saveButton);
    expect(find.text('Enter a goal name'), findsOneWidget);
    expect(find.text('Enter a whole amount of at least 1'), findsOneWidget);
    expect(find.text('Enter a whole amount of at least 0'), findsOneWidget);
    expect(storage.getRewardGoals(), isEmpty);

    await tester.enterText(name, '  Bike Lights  ');
    await tester.enterText(target, '1');
    await tester.enterText(saved, '0');
    await tapAndWaitForHive(tester, saveButton,
        () => storage.getRewardGoals().isNotEmpty && !tester.any(saveButton),
        expected: 'Saving creates a goal and closes the editor');
    final created = storage.getRewardGoals().single;
    expect(created.name, 'Bike Lights');
    expect(created.targetAmountRupees, 1);
    expect(created.savedAmountRupees, 0);
    expect(created.history.single.title, 'Goal created');
    expect(
      tester
          .widget<ElevatedButton>(
              find.widgetWithText(ElevatedButton, 'Add money'))
          .onPressed,
      isNull,
      reason: 'With zero reward budget, funding must be disabled',
    );

    await tapVisible(tester, find.text('Bike Lights'));
    expect(find.text('Financial Progress'), findsOneWidget);
    expect(find.text('Milestones'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tapVisible(tester, find.widgetWithText(OutlinedButton, 'Edit'));
    expect(find.text('Edit Goal'), findsOneWidget);
    await tester.enterText(saved, '1');
    await tapAndWaitForHive(
        tester,
        saveButton,
        () =>
            storage.getRewardGoals().single.isAchieved &&
            !tester.any(saveButton),
        expected: 'Saving an achieved goal closes the editor');
    expect(storage.getRewardGoals().single.id, created.id);
    expect(find.text('Goal achieved'), findsOneWidget);
    await tapVisible(
        tester, find.widgetWithText(ChoiceChip, RewardGoal.statusInProgress));
    expect(find.text('Bike Lights'), findsNothing);
    await tapVisible(
        tester, find.widgetWithText(ChoiceChip, RewardGoal.statusAchieved));
    expect(find.text('Bike Lights'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('goal funding validates the amount and recovers a stale record',
      (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    await tester.runAsync(() async {
      final snapshot = ProductivitySnapshot(
        date: today,
        bothHours: 0,
        importantHours: 0,
        urgentHours: 0,
        neitherHours: 0,
        totalHours: 0,
        totalPoints: 20 * rewardPointsPerRupee,
        basePoints: 20 * rewardPointsPerRupee,
        streakBonusPoints: 0,
        productivityScore: 100,
        rating: 'Excellent',
        completedTasks: 1,
        routineCompletions: 0,
        projectPhasesCompleted: 0,
        completedTaskNames: const ['Seeded completed work'],
        pointEvents: const [],
      );
      await Hive.box<List>('tasksBox').put(
        '__productivity_snapshot__${today.toIso8601String().split('T').first}',
        snapshot.toStorageList(),
      );
      await storage.saveRewardGoal(RewardGoal(
        id: 'reward-bike-lock',
        name: 'Bike Lock',
        targetAmountRupees: 10,
        savedAmountRupees: 7,
        createdAt: today,
      ));
    });
    expect(storage.getRewardMoneySummary().availableRupees, 20);
    await mount(tester);
    await tapVisible(tester, find.text('Reward budget summary'));
    expect(find.text('Goal summary'), findsOneWidget);
    await tapVisible(tester, find.text('Reward budget summary'));
    await tapVisible(tester, find.widgetWithText(ElevatedButton, 'Add money'));
    final addMoney = find.widgetWithText(FilledButton, 'Add money');
    final amount = find.widgetWithText(TextField, 'Amount (INR)');
    for (final invalid in ['0', '2.5', '21']) {
      await tester.enterText(amount, invalid);
      await tapVisible(tester, addMoney);
      expect(find.text('Enter a positive whole amount within your budget'),
          findsOneWidget);
      expect(storage.getRewardLedgerEntries(), isEmpty);
      expect(storage.getRewardGoals().single.savedAmountRupees, 7);
    }
    await tester.enterText(amount, '20');
    await tester.enterText(
        find.widgetWithText(TextField, 'Note'), 'Final top-up');
    final beforeFunding = storage.getRewardGoals().single;
    await tester.runAsync(() => storage.deleteRewardGoal(beforeFunding.id));
    await tapAndWaitForHive(tester, addMoney,
        () => tester.any(find.text('Could not save. Please retry.')),
        expected: 'The editor reports that the goal could not be funded');
    expect(storage.getRewardLedgerEntries(), isEmpty);
    expect(storage.getRewardMoneySummary().availableRupees, 20);
    expect(tester.widget<TextField>(amount).controller?.text, '20');
    await tester.runAsync(() => storage.saveRewardGoal(beforeFunding));
    await tapAndWaitForHive(
        tester,
        addMoney,
        () =>
            storage.getRewardLedgerEntries().isNotEmpty &&
            !tester.any(addMoney) &&
            tester.any(find.text('Goal money updated')),
        expected: 'Funding creates one ledger entry and closes the dialog');
    final goal = storage.getRewardGoals().single;
    final ledger = storage.getRewardLedgerEntries().single;
    expect(goal.savedAmountRupees, 10);
    expect(goal.isAchieved, isTrue);
    expect(ledger.goalId, goal.id);
    expect(ledger.amountRupees, 3);
    expect(ledger.note, 'Final top-up');
    expect(ledger.balanceAfter, 17);
    expect(storage.getRewardMoneySummary().availableRupees, 17);
    expect(find.text('Goal money updated'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('goal accepts a same-day deadline and discards cancelled edits',
      (tester) async {
    final original = RewardGoal(
      id: 'camping',
      name: 'Camping Kit',
      targetAmountRupees: 100,
      createdAt: DateTime(2026, 6, 12),
      startDate: DateTime(2026, 6, 15),
      deadline: DateTime(2026, 6, 20),
    );
    await tester.runAsync(() => storage.saveRewardGoal(original));
    await mount(tester);

    final edit = find.widgetWithText(OutlinedButton, 'Edit');
    final save = find.widgetWithText(ElevatedButton, 'Save Goal');
    final deadline =
        find.widgetWithText(TextFormField, 'Deadline (YYYY-MM-DD)');
    Future<void> selectDeadline(int date) async {
      await tapVisible(tester, deadline);
      await tapVisible(
          tester,
          find.descendant(
            of: find.byType(DatePickerDialog),
            matching: find.text('$date'),
          ));
      await tapVisible(tester, find.widgetWithText(TextButton, 'OK'));
    }

    await tapVisible(tester, edit);
    await selectDeadline(14);
    await tapVisible(tester, save);
    expect(find.text('Deadline must be on or after the start date'),
        findsOneWidget);
    expect(storage.getRewardGoals().single.deadline, original.deadline);
    await selectDeadline(15);
    await tapVisible(tester,
        find.widgetWithText(DropdownButtonFormField<String>, 'Goal Category'));
    await tapVisible(tester, find.text('Travel').last);
    await tapVisible(
        tester, find.widgetWithText(DropdownButtonFormField<String>, 'Status'));
    await tapVisible(tester, find.text(RewardGoal.statusPaused).last);
    await tapAndWaitForHive(
        tester,
        save,
        () =>
            storage.getRewardGoals().single.effectiveStatus ==
                RewardGoal.statusPaused &&
            !tester.any(save),
        expected: 'A same-day deadline is valid and the updated goal is saved');

    final updated = storage.getRewardGoals().single;
    expect(updated.id, original.id);
    expect(updated.deadline, original.startDate);
    expect(updated.category, 'Travel');
    expect(updated.history.map((entry) => entry.title),
        ['Goal created', 'Status changed']);
    await tapVisible(
        tester, find.widgetWithText(ChoiceChip, RewardGoal.statusPaused));
    await tapVisible(tester, edit);
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Goal Name'), 'Replace my title');
    await tapVisible(tester, find.widgetWithText(TextButton, 'Cancel'));
    expect(find.text(original.name), findsOneWidget);
    expect(storage.getRewardGoals().single.toStorageList(),
        updated.toStorageList());
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(milliseconds: 400));
  });
}
