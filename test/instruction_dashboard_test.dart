import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/instruction_dashboard_view.dart';
import 'package:momentum/services/hive_service.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  final storage = HiveService.instance;
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('instructions_');
    Hive.init(directory.path);
    await storage.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: InstructionDashboardView(hiveService: storage),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('a long instruction status wraps at 200% text', (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    const name = 'Evening Shutdown Checklist';
    const level = 'Completed The Extended Evening Routine';
    await tester.runAsync(() => storage.saveInstruction(InstructionRule(
          id: 'shutdown-checklist',
          name: name,
          createdAt: today,
          linkedTask: 'Primary Release Review',
          history: [
            InstructionHistoryEntry(
              date: today,
              status: InstructionHistoryEntry.statusFollowed,
              levelId: 'extended',
              levelName: level,
            ),
          ],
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
      home: InstructionDashboardView(hiveService: storage),
    ));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text(name), 300);
    expect(find.text(level), findsOneWidget);
    expect(
        find.textContaining('Linked: Primary Release Review'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('linking an instruction to a task preserves the selected phase',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final date = DateUtils.dateOnly(DateTime.now());
    await tester.runAsync(() async {
      await storage.addTask(
          date,
          Task(
            task: 'Release Review',
            dueDate: date,
            steps: [TaskStep(name: 'Check changelog')],
          ));
      await storage.addTask(
          date,
          Task(
            task: 'Daily Walk',
            dueDate: date,
            repeatTask: true,
            repeatFrequency: 'Daily',
          ));
    });
    await mount(tester);
    await tapVisible(tester, find.byKey(const ValueKey('add-instruction')));
    final save = find.widgetWithText(ElevatedButton, 'Save');
    await tapVisible(tester, save);
    expect(find.text('Enter an instruction name'), findsOneWidget);
    expect(storage.getInstructions(), isEmpty);

    const title = 'Check Release Checklist';
    await tester.enterText(
        find.widgetWithText(TextField, 'Instruction Name'), title);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tapVisible(
        tester, find.widgetWithText(InkWell, 'No linked task selected').last);
    final search = find.widgetWithText(TextField, 'Search Task...');
    await tester.enterText(search, 'missing task');
    await tester.pumpAndSettle();
    expect(find.text('No matching tasks found.'), findsOneWidget);
    await tester.enterText(search, 'rElEaSe');
    await tester.pumpAndSettle();
    expect(find.text('Daily Walk'), findsNothing);
    expect(find.text('Release Review'), findsOneWidget);
    await tapVisible(
        tester, find.widgetWithText(CheckboxListTile, 'Release Review'));
    await tapVisible(tester, find.text('Use Selected'));
    await tapVisible(tester, find.text('All Phases'));
    await tapVisible(tester, find.text('Check changelog').last);
    await tapAndWaitForHive(tester, save,
        () => storage.getInstructions().isNotEmpty && !tester.any(save),
        expected: 'Saving the linked instruction closes the editor');

    final rule = storage.getInstructions().single;
    expect(rule.linkedTasks, ['Release Review']);
    expect(rule.linkedPhases, ['Check changelog']);
    await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Standalone'));
    expect(find.text(title), findsNothing);
    await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Linked'));
    await tapVisible(tester, find.text(title));
    expect(find.text('Update Today'), findsNothing);
    await tapVisible(tester, find.text('Edit Instruction'));
    expect(find.text('Check changelog'), findsOneWidget);
    await tapVisible(
        tester, find.widgetWithText(InkWell, 'Release Review').last);
    await tapVisible(tester, find.text('Clear'));
    expect(find.text('Linked Phase (Optional)'), findsNothing);
    await tapAndWaitForHive(
        tester,
        save,
        () =>
            storage.getInstructions().single.isStandalone && !tester.any(save),
        expected: 'Saving the unlinked instruction closes the editor');
    expect(storage.getInstructions().single.id, rule.id);
    expect(storage.getInstructions().single.linkedPhases, isEmpty);
    expect(find.text(title), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('revising a followed instruction to missed removes its bonus',
      (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    const title = 'Prepare For Review';
    const notes = InstructionOption(
      id: 'notes',
      name: 'Gather notes',
      bonusPoints: 10,
      pointsEarned: 2,
    );
    const rubric = InstructionOption(
      id: 'rubric',
      name: 'Read rubric',
      bonusPoints: 20,
      pointsEarned: 4,
      description: 'Review each criterion',
    );
    await tester.runAsync(() => storage.saveInstruction(InstructionRule(
          id: 'review',
          name: title,
          description: 'Prepare evidence',
          createdAt: today,
          options: const [notes, rubric],
        )));
    await mount(tester);

    Future<void> openUpdate() async {
      await tapVisible(tester, find.text(title));
      await tapVisible(tester, find.text('Update Today'));
    }

    await openUpdate();
    final notesTile =
        find.widgetWithText(CheckboxListTile, 'Gather notes (+10 Points)');
    final rubricTile =
        find.widgetWithText(CheckboxListTile, 'Read rubric (+20 Points)');
    expect(find.text('Completion Percentage: 0%'), findsOneWidget);
    await tapVisible(tester, notesTile);
    expect(find.text('Completion Percentage: 50%'), findsOneWidget);
    await tapVisible(tester, rubricTile);
    expect(find.text('Total Bonus Points: +30'), findsOneWidget);
    expect(find.text('Completion Percentage: 100%'), findsOneWidget);
    final save = find.widgetWithText(ElevatedButton, 'Save Update');
    await tapAndWaitForHive(
        tester,
        save,
        () =>
            storage.getProductivitySnapshotForDate(today).timingBonusPoints ==
                30 &&
            tester.any(find.text('Done')),
        expected:
            'The followed update applies the bonus and shows its receipt');
    expect(find.text('Bonus Points Earned: +30'), findsOneWidget);
    final followed = storage.getInstructions().single.history.single;
    expect(followed.followed, isTrue);
    expect(followed.selectedOptions.map((option) => option.id),
        ['notes', 'rubric']);
    expect(followed.pointsEarned, 6);
    await tapVisible(tester, find.text('Done'));

    await tapVisible(tester, find.text('Followed Today'));
    expect(find.text('Followed Today Instructions'), findsOneWidget);
    expect(find.text('Bonus: +30 Points'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await openUpdate();
    expect(tester.widget<CheckboxListTile>(rubricTile).value, isTrue);
    await tapVisible(
        tester, find.widgetWithText(RadioListTile<String>, 'Missed'));
    expect(tester.widget<CheckboxListTile>(rubricTile).enabled, isFalse);
    await tapAndWaitForHive(
        tester,
        save,
        () =>
            storage.getInstructions().single.history.single.missed &&
            storage.getProductivitySnapshotForDate(today).timingBonusPoints ==
                0 &&
            tester.any(find.text('Done')),
        expected: 'The missed update removes the bonus and shows its receipt');
    final missed = storage.getInstructions().single.history.single;
    expect(missed.bonusPoints, 0);
    expect(missed.pointsEarned, 0);
    expect(missed.selectedOptions, isEmpty);
    expect(find.text('Bonus Points Earned: +0'), findsOneWidget);
    await tapVisible(tester, find.text('Done'));

    for (final period in ['Weekly', 'Monthly', 'Yearly']) {
      await tapVisible(tester, find.widgetWithText(ChoiceChip, period));
      expect(find.text('$period Completion'), findsOneWidget);
    }
    await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Missed'));
    await tapVisible(tester, find.text(title));
    await tapVisible(tester, find.text('Delete Instruction'));
    await tapVisible(tester, find.text('Keep'));
    expect(storage.getInstructions(), hasLength(1));
    await tapVisible(tester, find.text(title));
    await tapVisible(tester, find.text('Delete Instruction'));
    await tapAndWaitForHive(
        tester,
        find.widgetWithText(FilledButton, 'Delete'),
        () =>
            storage.getInstructions().isEmpty && tester.any(find.text('Undo')),
        expected: 'Deleting the instruction offers Undo');
    await tapAndWaitForHive(
        tester,
        find.text('Undo'),
        () =>
            storage.getInstructions().isNotEmpty &&
            tester.any(find.text(title)),
        expected: 'Undo restores the instruction to the filtered list');
    expect(storage.getInstructions().single.history.single.missed, isTrue);
    expect(find.text(title), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.byType(InstructionDashboardView)))
        .removeCurrentSnackBar();
    expect(tester.takeException(), isNull);
  });
}
