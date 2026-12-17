import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/quick_add_task_dialog.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  final storage = HiveService.instance;
  final day = DateTime(2028, 2, 29);
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('task_editor_qa_');
    Hive.init(directory.path);
    await storage.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> open(WidgetTester tester,
      {Task? task, Future<void> Function(Task)? onSave}) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showTaskFormDialog(context,
                date: day,
                initialTask: task,
                actionLabel: task == null ? 'Add Task' : 'Save Task',
                onSave: onSave),
            child: const Text('Open editor'),
          ),
        ),
      ),
    ));
    await tapVisible(tester, find.text('Open editor'));
  }

  Finder field(String label) => find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.labelText == label);

  Future<void> enter(WidgetTester tester, String label, String value,
      {Finder? within}) async {
    final input = within == null
        ? field(label)
        : find.descendant(of: within, matching: field(label));
    await tester.ensureVisible(input);
    await tester.enterText(input, value);
    await tester.pumpAndSettle();
  }

  Future<void> choose<T>(
      WidgetTester tester, String label, String value) async {
    await tapVisible(
        tester, find.widgetWithText(DropdownButtonFormField<T>, label));
    await tapVisible(tester, find.text(value).last);
  }

  testWidgets('task save failure leaves linked instructions in the draft',
      (tester) async {
    var attempts = 0;
    await open(tester, onSave: (task) async {
      if (++attempts == 1) {
        throw const FileSystemException('Fixture write failed');
      }
      await storage.addTask(task.dueDate, task);
    });
    await enter(tester, 'Task Name *', 'Draft release');
    await tapVisible(tester, find.text('Repeat and more options'));
    await enter(tester, 'Phase 1 Name', 'Review');
    await tapVisible(tester, find.text('Add Instruction'));
    await enter(tester, 'Instruction Name', 'Check rollback notes');
    await enter(tester, 'Description', 'Verify the recovery steps in staging',
        within: find.widgetWithText(AlertDialog, 'Add Task Instruction'));
    await choose<String>(tester, 'Attach To', 'Phase: Review');
    await choose<String>(tester, 'Repeat Type', InstructionRule.repeatWeekly);
    await tapVisible(tester, find.widgetWithText(ElevatedButton, 'Save'));

    expect(find.text('1 pending'), findsOneWidget);
    expect(storage.getInstructions(), isEmpty);
    final save = find.widgetWithText(ElevatedButton, 'Add Task');
    await tapVisible(tester, save);
    expect(find.textContaining('Could not save'), findsOneWidget);
    expect(storage.getInstructions(), isEmpty);
    expect(storage.getMasterTaskOccurrencesForDate(day), isEmpty);
    expect(find.text('1 pending'), findsOneWidget);

    await enter(tester, 'Task Name *', 'Publish release');
    await tapAndWaitForHive(tester, save,
        () => !tester.any(save) && storage.getInstructions().length == 1,
        expected: 'Retry commits both the task and its linked instruction');
    final task = storage.getMasterTaskOccurrencesForDate(day).single;
    final instruction = storage.getInstructions().single;
    expect(attempts, 2);
    expect(task.task, 'Publish release');
    expect(task.steps!.single.name, 'Review');
    expect(instruction.linkedTasks, ['Publish release']);
    expect(instruction.linkedPhases, ['Review']);
    expect(instruction.repeatType, InstructionRule.repeatWeekly);
    expect(instruction.description, 'Verify the recovery steps in staging');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a task draft survives keeping edits and clears when discarded',
      (tester) async {
    var saves = 0;
    await open(tester, onSave: (_) async => saves++);
    await enter(tester, 'Task Name *', 'Uncommitted release');
    await tapVisible(tester, find.widgetWithText(TextButton, 'Cancel'));
    expect(find.text('Discard task changes?'), findsOneWidget);
    await tapVisible(tester, find.text('Keep editing'));
    expect(tester.widget<TextField>(field('Task Name *')).controller!.text,
        'Uncommitted release');
    await tapVisible(tester, find.widgetWithText(TextButton, 'Cancel'));
    await tapVisible(tester, find.text('Discard'));
    expect(field('Task Name *'), findsNothing);
    expect(storage.getMasterTaskOccurrencesForDate(day), isEmpty);
    expect(saves, 0);
  });

  testWidgets('new categories and delegates persist with the current task',
      (tester) async {
    await open(tester, onSave: (task) => storage.addTask(task.dueDate, task));
    await enter(tester, 'Task Name *', 'Assign release review');
    await tapVisible(tester, find.text('Repeat and more options'));
    for (final (fieldName, command, value, records) in [
      ('Category', 'Add Category', 'Editorial', storage.getCategories),
      (
        'Delegate (Optional)',
        'Add Delegate',
        'Morgan Reed',
        storage.getDelegates
      ),
    ]) {
      final dropdown =
          find.widgetWithText(DropdownButtonFormField<String>, fieldName);
      await tapVisible(tester, dropdown);
      final item = find.textContaining(command).last;
      await tester.runAsync(() => tester.tap(item.hitTestable()));
      await tester.pumpAndSettle();
      final dialog = find.widgetWithText(AlertDialog, command);
      final input =
          find.descendant(of: dialog, matching: find.byType(TextField));
      await tester.enterText(input, '  $value  ');
      final save = find.descendant(of: dialog, matching: find.text('Save'));
      await tapAndWaitForHive(
          tester, save, () => records().contains(value) && !tester.any(dialog),
          expected: 'The new $fieldName option is saved');
    }
    final save = find.widgetWithText(ElevatedButton, 'Add Task');
    await tapAndWaitForHive(
        tester,
        save,
        () =>
            storage.getMasterTaskOccurrencesForDate(day).length == 1 &&
            !tester.any(save),
        expected: 'Saving uses the new category and delegate');
    final saved = storage.getMasterTaskOccurrencesForDate(day).single;
    expect(saved.category, 'Editorial');
    expect(saved.delegatedTo, 'Morgan Reed');
    expect(tester.takeException(), isNull);
  });

  testWidgets('editing a routine clears its bonus window only when disabled',
      (tester) async {
    final task = Task(
      task: 'Weekly review',
      dueDate: DateTime(day.year, day.month, day.day, 23, 45),
      description: 'Keep review notes\n'
          '⏰ Schedule Start: 23:45\n'
          '⏰ Schedule End: 00:15\n'
          '⏰ Schedule Bonus: 50',
      repeatTask: true,
      repeatFrequency: 'Weekly',
      estimatedMinutes: 30,
    );
    Task? saved;
    await open(tester, task: task, onSave: (result) async => saved = result);
    final bonus = find.widgetWithText(SwitchListTile, '⏰ Schedule Time Bonus');
    expect(tester.widget<SwitchListTile>(bonus).value, isTrue);
    expect(find.text('+50 points'), findsOneWidget);
    await choose<int>(tester, 'Bonus Points', '+75 points');
    final save = find.widgetWithText(ElevatedButton, 'Save Task');
    await tapVisible(tester, save);
    expect(saved!.dueDate, task.dueDate);
    expect(saved!.description, contains('⏰ Schedule End: 00:15'));
    expect(saved!.description, contains('⏰ Schedule Bonus: 75'));

    await tapVisible(tester, find.text('Open editor'));
    await tapVisible(tester, bonus);
    expect(find.text('Bonus Points'), findsNothing);
    await tapVisible(tester, save);
    expect(saved!.id, task.id);
    expect(saved!.recurringSeriesId, task.recurringSeriesId);
    expect(saved!.repeatFrequency, 'Weekly');
    expect(saved!.estimatedMinutes, 30);
    expect(saved!.description, 'Keep review notes');
    expect(tester.takeException(), isNull);
  });
}
