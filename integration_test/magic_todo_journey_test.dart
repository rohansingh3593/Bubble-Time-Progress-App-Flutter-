import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/main.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('create, review, complete, reopen and recover a Magic Todo task',
      (tester) async {
    final directory =
        await (await getTemporaryDirectory()).createTemp('magic_todo_qa_');
    final storage = HiveService.instance;
    Hive.init(directory.path);
    await storage.init();
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    const originalName = 'Write a launch brief';
    const updatedName = 'Write the release brief';
    List<Task> tasks() => storage
        .getAllTasksByDate()
        .values
        .expand((list) => list)
        .where((task) => !storage.isDailyJournalTask(task))
        .toList();

    Future<void> mount() async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: MainScreen(hiveService: storage),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder finder, {bool settle = true}) async {
      expect(finder, findsOneWidget);
      await tester.ensureVisible(finder);
      await tester.pump();
      await tester.tap(finder);
      if (settle) await tester.pumpAndSettle();
    }

    Future<void> waitFor(Finder finder, {int count = 1}) async {
      final clock = Stopwatch()..start();
      while (finder.evaluate().length != count &&
          clock.elapsed < const Duration(seconds: 15)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(finder, findsNWidgets(count));
    }

    Future<void> input(Finder finder, String value) async {
      await tester.ensureVisible(finder);
      await tester.enterText(finder, value);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
    }

    await mount();
    await tap(find.text('Add task'));
    await input(find.widgetWithText(TextField, 'Task Name *'), originalName);
    await tap(find.text('Magic Todo'));
    await tap(find.text('Suggest subtasks'), settle: false);
    await waitFor(find.text('Suggested subtasks'));
    expect(tasks(), isEmpty);

    await tap(find.text('Define the audience and outcome'));
    await input(find.widgetWithText(TextFormField, 'Subtask name'),
        'Define the audience and goal');
    await input(find.widgetWithText(TextFormField, 'Duration in minutes'), '8');
    await tap(find.byWidgetPredicate((widget) =>
        widget is Text && widget.data == 'Define the audience and goal'));
    await tap(
        find.byTooltip('Actions for subtask 1, Define the audience and goal'));
    await tap(find.text('Move down'));
    await tap(
        find.byTooltip('Actions for subtask 3, Collect reference material'));
    await tap(find.text('Delete subtask'));
    await tap(find.text('Add subtask'));
    await input(find.widgetWithText(TextFormField, 'Subtask name'),
        'Send the approved brief');
    await tap(find.text('Apply to draft'));
    expect(tasks(), isEmpty);
    await tap(find.widgetWithText(ElevatedButton, 'Add Task'));
    await waitFor(find.text('0 of 4 subtasks'));
    final initial = tasks().single;
    expect(initial.steps!.map((step) => (step.name, step.minutes)), [
      ('Outline the main points', 10),
      ('Define the audience and goal', 8),
      ('Finalize the deliverable', 5),
      ('Send the approved brief', 15),
    ]);

    await tap(find.text('0 of 4 subtasks'));
    final parentButton = find.ancestor(
      of: find.text('Complete task'),
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    );
    expect(tester.widget<FilledButton>(parentButton).onPressed, isNull);
    await tap(find.widgetWithText(CheckboxListTile, 'Outline the main points'));
    await waitFor(find.text('1 of 4 subtasks complete'));
    await tap(find.text('Focus'));
    await tap(find.text('Finish step'));
    await waitFor(find.text('Finalize the deliverable'));
    final focusStep = storage.magicFocusCheckpoint!.itemId;
    await tap(find.byTooltip('Back'));
    await tap(find.text('Save and exit'));
    await waitFor(find.text('2 of 4 subtasks complete'));
    await tester.pumpWidget(const SizedBox.shrink());
    await Hive.close();
    await storage.init();
    await mount();
    expect(storage.magicFocusCheckpoint!.itemId, focusStep);
    await tap(find.text('2 of 4 subtasks'));
    await tap(find.text('Resume focus'));
    expect(find.text('Start timer'), findsOneWidget);
    await tap(find.text('Skip'));
    await tap(find.byTooltip('Back'));
    await tap(find.text('End session'));
    await waitFor(find.text('2 of 4 subtasks complete'));
    expect(storage.magicFocusCheckpoint, isNull);
    await tap(
        find.widgetWithText(CheckboxListTile, 'Finalize the deliverable'));
    await waitFor(find.text('3 of 4 subtasks complete'));
    await tap(find.widgetWithText(CheckboxListTile, 'Send the approved brief'));
    await waitFor(find.text('4 of 4 subtasks complete'));
    expect(tasks().single.done, isFalse);
    await tap(parentButton);
    await waitFor(find.text('Reopen task'));
    expect(tasks().single.done, isTrue);
    await tap(find.text('Reopen task'));
    await waitFor(find.text('Complete task'));
    expect(tasks().single.done, isFalse);
    await tap(find.text('Edit task'));
    final editor = find.widgetWithText(TextField, 'Task Name *');
    await input(editor, updatedName);
    await tap(find.widgetWithText(ElevatedButton, 'Save task'));
    await waitFor(editor, count: 0);
    await waitFor(find.text(updatedName));
    expect(tasks().single.task, updatedName);
    expect(tasks().single.done, isFalse);
    await tap(find.widgetWithText(CheckboxListTile, 'Send the approved brief'));
    await waitFor(find.text('3 of 4 subtasks complete'));
    expect(tasks().single.steps!.last.completedAt, isNull);
    await tap(find.byTooltip('Back'));

    await tester.pumpWidget(const SizedBox.shrink());
    await Hive.close();
    await storage.init();
    await mount();
    expect(find.text(updatedName), findsOneWidget);
    await tap(find.text('3 of 4 subtasks'));
    expect(find.text('3 of 4 subtasks complete'), findsOneWidget);
    expect(tasks().single.id, initial.id);
    await tap(find.byTooltip('Back'));

    await tap(find.text('More'));
    await tap(find.widgetWithText(ActionChip, 'Tasks'));
    await tap(find.byTooltip('Actions for $updatedName'));
    await tap(find.text('Delete'));
    await tap(find.widgetWithText(FilledButton, 'Delete'));
    await waitFor(find.text('Undo'));
    expect(tasks(), isEmpty);
    await tap(find.text('Undo'));
    await waitFor(find.text('3 of 4 subtasks'));
    expect(tasks().single.id, initial.id);
    expect(
        tasks().single.steps!.where((step) => step.isCompleted), hasLength(3));

    final now = DateTime.now();
    final existing = Task(task: 'Prepare a weekly report', dueDate: now);
    await storage.addTask(now, existing);
    final cardAction = find.byTooltip('Magic Todo for Prepare a weekly report');
    await waitFor(cardAction);
    await tap(cardAction);
    await tap(find.text('Essentials'));
    await tap(find.text('Suggest subtasks'), settle: false);
    await waitFor(find.text('Suggested subtasks'));
    await tap(find.text('Apply to task'));
    await waitFor(find.text('Saved checklist'));
    expect(find.text('0 of 2 subtasks complete'), findsOneWidget);
    expect(storage.findStoredTask(existing.id)!.steps, hasLength(2));

    await tap(find.text('Suggestions'));
    await tap(find.widgetWithText(ChoiceChip, 'Estimate'));
    await tap(find.text('Generate estimate'));
    final assumption = find.widgetWithText(TextField, 'Assumptions');
    await input(assumption, 'Planning with current references.');
    final applyEstimate = find.widgetWithText(FilledButton, 'Apply to task');
    final tappableEstimate = applyEstimate.hitTestable();
    final applyWait = Stopwatch()..start();
    while (tappableEstimate.evaluate().isEmpty &&
        applyWait.elapsed < const Duration(seconds: 15)) {
      // The footer moves when the Android keyboard closes.
      if (applyEstimate.evaluate().length == 1) {
        await Scrollable.ensureVisible(tester.element(applyEstimate),
            alignment: 0.5);
      }
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tappableEstimate, findsOneWidget);
    await tester.tap(tappableEstimate);
    await waitFor(assumption, count: 0);
    await waitFor(find.text('Planning with current references.'));
    final range = storage.findStoredTask(existing.id)?.magicEstimate;
    expect(range?.overridden, isTrue);
    expect(range?.assumptions, 'Planning with current references.');
    expect(find.text('Planning with current references.'), findsOneWidget);

    final parent = storage.findStoredTask(existing.id)!.steps!.first;
    await tap(find.byTooltip('Break down ${parent.name} further'));
    await tap(find.text('Essentials'));
    await tap(find.text('Suggest subtasks'), settle: false);
    await waitFor(find.text('Suggested subtasks'));
    await tap(find.text('Apply to task'));
    await waitFor(find.text('0 of 3 subtasks complete'));
    final plan = storage.findStoredTask(existing.id)!.steps!;
    expect(plan.where((step) => step.parentId == parent.id), hasLength(2));
    expect(find.text('0 of 3 subtasks complete'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('I02 saved estimate sets focus countdown and survives reopen',
      (tester) async {
    final directory =
        await (await getTemporaryDirectory()).createTemp('magic_estimate_qa_');
    final storage = HiveService.instance;
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    await storage.init();
    final today = DateUtils.dateOnly(DateTime.now());
    final task = Task(
      id: 'estimate-focus-qa',
      task: 'Review the briefing',
      dueDate: today,
      estimatedMinutes: 15,
    );
    await storage.addTask(today, task);

    Future<void> mount() async {
      await tester
          .pumpWidget(MaterialApp(home: MainScreen(hiveService: storage)));
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder finder) async {
      expect(finder, findsOneWidget);
      await tester.ensureVisible(finder);
      await tester.pump();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await mount();
    final magic = find.byTooltip('Magic Todo for Review the briefing');
    await tap(magic);
    await tap(find.widgetWithText(ChoiceChip, 'Estimate'));
    await tap(find.text('Generate estimate'));
    final likely = find.widgetWithText(TextField, 'Likely minutes');
    await tester.ensureVisible(likely);
    await tester.enterText(likely, '18');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tap(find.text('Apply to task'));
    final saved = storage.findStoredTask(task.id)!;
    expect(saved.magicEstimate?.likely, 18);
    expect(saved.magicEstimate?.overridden, isTrue);
    expect(saved.estimatedMinutes, 15);
    expect(saved.done, isFalse);

    await tap(magic);
    await tap(find.text('Focus'));
    expect(find.text('18:00'), findsOneWidget);
    expect(storage.magicFocusCheckpoint?.taskId, task.id);
    await tap(find.byTooltip('Back'));
    await tap(find.text('Save and exit'));
    final session = storage.magicFocusCheckpoint?.sessionId;
    expect(session, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await Hive.close();
    await storage.init();
    await mount();

    expect(storage.findStoredTask(task.id)?.magicEstimate?.toMap(),
        saved.magicEstimate?.toMap());
    expect(storage.magicFocusCheckpoint?.sessionId, session);
    await tap(magic);
    await tap(find.text('Focus'));
    expect(find.text('18:00'), findsOneWidget);
    expect(find.text('Start timer'), findsOneWidget);
    await tap(find.byTooltip('Back'));
    await tap(find.text('End session'));
    expect(storage.magicFocusCheckpoint, isNull);
    expect(storage.findStoredTask(task.id)?.done, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
