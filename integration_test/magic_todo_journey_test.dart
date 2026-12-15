import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/main.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/magic_local_model.dart';
import 'package:momentum/services/magic_model_tools.dart';
import 'package:momentum/services/magic_todo.dart';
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

    Future<void> waitFor(Finder finder) async {
      final clock = Stopwatch()..start();
      while (finder.evaluate().isEmpty &&
          clock.elapsed < const Duration(seconds: 15)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsOneWidget);
      await tester.pumpAndSettle();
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
    expect(find.text('1 of 4 subtasks complete'), findsOneWidget);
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
    await tap(find.widgetWithText(CheckboxListTile, 'Send the approved brief'));
    expect(tasks().single.done, isFalse);
    await tap(parentButton);
    expect(tasks().single.done, isTrue);
    await tap(find.text('Reopen task'));
    expect(tasks().single.done, isFalse);
    await tap(find.text('Edit task'));
    await input(find.widgetWithText(TextField, 'Task Name *'), updatedName);
    await tap(find.widgetWithText(ElevatedButton, 'Save task'));
    await waitFor(find.text(updatedName));
    expect(tasks().single.done, isFalse);
    await tap(find.widgetWithText(CheckboxListTile, 'Send the approved brief'));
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
    await tap(find.text('Apply to task'));
    await waitFor(find.text('Planning with current references.'));
    final range = storage.findStoredTask(existing.id)!.magicEstimate!;
    expect(range.overridden, isTrue);
    expect(range.assumptions, 'Planning with current references.');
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

  const modelPath = String.fromEnvironment('MOMENTUM_MAGIC_TEST_MODEL');
  const cases = [
    (MagicTool.breakdown, 'Prepare a five-minute talk on container gardening'),
    (MagicTool.rewrite, 'Send me the USD 42 by Friday, okay?'),
    (MagicTool.tone, 'Can you send the files today?'),
    (MagicTool.explain, 'What is a checksum?'),
    (MagicTool.decide, 'Email\nVideo call'),
  ];
  for (final (tool, input) in cases) {
    testWidgets('local GGUF through Flutter bridge: ${tool.label}',
        (tester) async {
      final model = MagicLocalModel.instance;
      expect(model.runtimeAvailable, isTrue);
      final request = (
        title: input,
        notes: '',
        context: input,
        detail: MagicDetail.essentials,
        tool: tool,
      );
      final settings = MagicToolSettings(
        simplicity: 'Very simple',
        includeReply: tool == MagicTool.tone,
        background:
            tool == MagicTool.decide ? 'Two time zones, ten minutes' : '',
      );
      final generation = model.start(magicModelPrompt(request, settings),
          grammar: magicModelGrammar(request, settings),
          testModelPath: modelPath);
      final result =
          readMagicModelResult(await generation.result, request, settings);
      switch (tool) {
        case MagicTool.breakdown:
          expect(result.steps, hasLength(2));
          final work = result.steps
              .map((step) => '${step.name} ${step.description}')
              .join(' ')
              .toLowerCase();
          expect(work, matches(r'talk|present|outline|slide'));
        case MagicTool.rewrite:
          expect(result.text, isNot(input));
          expect(result.text, contains('42'));
          expect(result.text, contains('Friday'));
          expect(result.text.toLowerCase(), matches(r'send (?:me|.* to me)'));
        case MagicTool.tone:
          expect(result.text, contains('Missing context'));
          expect(result.text, contains('Draft reply'));
        case MagicTool.explain:
          expect(result.text, contains('Key terms'));
          expect(result.text, contains('Example'));
        case MagicTool.decide:
          expect(result.text, contains('Disadvantages'));
          expect(result.text, contains('Constraints and tradeoffs'));
        case MagicTool.estimate:
          fail('Estimate uses the planning range editor.');
      }
    }, skip: modelPath.isEmpty);
  }
}
