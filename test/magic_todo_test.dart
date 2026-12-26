import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/constants/dashboard_themes.dart';
import 'package:momentum/main.dart';
import 'package:momentum/models/magic_focus_checkpoint.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/magic_todo/magic_focus_screen.dart';
import 'package:momentum/screens/magic_todo/magic_todo_screen.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/local_recovery.dart';
import 'package:momentum/services/magic_local_model.dart';
import 'package:momentum/services/magic_todo.dart';
import 'package:momentum/services/magic_model_tools.dart';
import 'package:momentum/utils/task_time_utils.dart';

void main() {
  final storage = HiveService.instance;
  late Directory directory;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    directory = await Directory.systemTemp.createTemp('momentum_magic_todo_');
    Hive.init(directory.path);
    await storage.init();
  });

  tearDown(() async {
    await TestWidgetsFlutterBinding.instance.runAsync(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
  });

  void viewport(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
  }

  Future<void> tap(WidgetTester tester, Finder finder,
      {bool settle = true}) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    if (settle) await tester.pumpAndSettle();
  }

  Future<void> openTestRoute(
    WidgetTester tester, {
    Future<MagicSuggestion> Function(MagicRequest)? generate,
    LocalMagicGeneration Function(String prompt, String grammar)? startModel,
    Future<void> Function(MagicTodoChange)? apply,
    String title = 'Write a team update',
    double scale = 1,
  }) async {
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Builder(builder: (context) {
        return Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => MagicTodoScreen(
                title: title,
                notes: 'Share progress, risks and next steps.',
                savedSteps: const [],
                minutes: 15,
                generate: generate,
                startModel: startModel,
                onApply: apply,
              ),
            )),
            child: const Text('Open Magic Todo'),
          ),
        );
      }),
    ));
    await tap(tester, find.text('Open Magic Todo'));
  }

  test('checklist updates retain task identity and other subtasks', () async {
    final now = DateTime.now();
    final intro = TaskStep(name: 'Draft introduction', minutes: 10);
    final review = TaskStep(name: 'Review title', status: 'Cancelled');
    final original = Task(
      task: 'Write a brief',
      description: 'Keep these notes',
      dueDate: now,
      steps: [intro, review],
    );
    await storage.addTask(now, original);
    await storage.setTaskStepCompleted(original, intro.id, true,
        actualMinutes: 3);
    final checked = storage.findStoredTask(original.id)!;
    expect(checked.description, original.description);
    expect(checked.done, isFalse);
    expect(checked.status, 'In Progress');
    expect(checked.steps!.map((step) => step.id), [intro.id, review.id]);
    expect(checked.steps!.first.recordedMinutes, 3);
    expect(checked.steps!.first.completedAt, isNotNull);
    expect(checked.steps!.last.isCancelled, isTrue);

    await expectLater(
      storage.setTaskStepCompleted(original, review.id, true),
      throwsStateError,
    );
    await expectLater(
      storage.setTaskStepCompleted(original, 'missing-step', true),
      throwsStateError,
    );
    await storage.setTaskStepCompleted(original, intro.id, true,
        actualMinutes: 99);
    expect(
        storage.findStoredTask(original.id)!.steps!.first.recordedMinutes, 3);
    await storage.setTaskStepCompleted(original, intro.id, false);
    final reopened = storage.findStoredTask(original.id)!.steps!.first;
    expect(reopened.isCompleted, isFalse);
    expect(reopened.actualMinutes, isNull);
    expect(reopened.completedAt, isNull);

    final future = DateTime(now.year, now.month, now.day + 1);
    final scheduled =
        Task(task: 'Future work', dueDate: future, steps: [intro]);
    await storage.addTask(future, scheduled);
    await expectLater(
      storage.setTaskStepCompleted(scheduled, intro.id, true),
      throwsStateError,
    );
  });

  testWidgets('focus keeps a step available when its save fails',
      (tester) async {
    viewport(tester, const Size(320, 720));
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
      home: MagicFocusScreen(
        title: 'Saved task',
        steps: [TaskStep(name: 'Draft introduction', minutes: 2)],
        isPreview: false,
        onFinishStep: (step, minutes) async {
          calls++;
          if (calls == 1) throw StateError('Test write failure');
        },
      ),
    ));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Finish step'));
    expect(find.text('Session progress · 0 of 1 steps done'), findsOneWidget);
    expect(find.textContaining('Could not save this subtask'), findsOneWidget);
    await tap(tester, find.text('Finish step'));
    expect(find.text('Session complete'), findsOneWidget);
    expect(find.textContaining('Could not save this subtask'), findsNothing);
  });

  test('a modified focus step and a deleted task fail with a stale reference',
      () async {
    final day = DateTime.now();
    final step = TaskStep(name: 'Draft report', minutes: 10);
    final task = Task(task: 'Report', dueDate: day, steps: [step]);
    await storage.addTask(day, task);
    await storage.mutateTaskByReference(
      task,
      (current) => current.copyWith(steps: [step.copyWith(minutes: 20)]),
    );
    await expectLater(
      storage.setTaskStepCompleted(task, step.id, true, expectedStep: step),
      throwsA(isA<StaleTaskReference>()),
    );
    expect(storage.findStoredTask(task.id)!.steps!.single.isCompleted, isFalse);
    expect(await storage.deleteTaskByReference(task), isTrue);
    await expectLater(
      storage.mutateTaskByReference(
          task, (current) => current.copyWith(done: true)),
      throwsA(isA<StaleTaskReference>()),
    );
    expect(storage.findStoredTask(task.id), isNull);
  });

  test('five rule-based detail levels incorporate task notes', () async {
    final request = (
      title: 'I need to write a team update',
      notes: '- Gather current milestones',
      context: '',
      detail: MagicDetail.balanced,
      tool: MagicTool.breakdown,
    );
    for (final detail in MagicDetail.values) {
      final result = await generateMagicSuggestion((
        title: 'Write a team update',
        notes: request.notes,
        context: request.context,
        detail: detail,
        tool: request.tool,
      ));
      expect(result.steps, hasLength(detail.count));
      expect(
          result.steps.any((step) => step.name == 'Gather current milestones'),
          isTrue);
    }
  });

  test(
      'nested steps and planning estimates round-trip without affecting actual time',
      () async {
    final now = DateTime.now();
    final root = TaskStep(name: 'Prepare', minutes: 40);
    final leaf = TaskStep(name: 'Write', minutes: 12, parentId: root.id);
    const estimate = TaskEstimate(
        low: 9,
        likely: 12,
        high: 19,
        assumptions: 'References ready',
        uncertainty: 'Review may take longer',
        overridden: true);
    final task = Task(
        task: 'Prepare a brief',
        dueDate: now,
        steps: [root, leaf],
        magicEstimate: estimate);
    await storage.addTask(now, task);
    await expectLater(
        storage.setTaskStepCompleted(task, root.id, true), throwsStateError);
    await storage.setTaskStepCompleted(task, leaf.id, true, actualMinutes: 4);
    await Hive.close();
    await storage.init();
    final recovered = storage.findStoredTask(task.id)!;
    expect(recovered.steps!.last.parentId, root.id);
    expect(recovered.magicEstimate!.toMap(), estimate.toMap());
    expect(taskPlannedMinutes(recovered), 12);
    expect(taskRecordedMinutesForDay(recovered), 4);
  });

  test('focus checkpoint recovers the same task and rejects stale writers',
      () async {
    const checkpoint = MagicFocusCheckpoint(
        sessionId: 'original',
        taskId: 'task',
        itemId: 'step',
        elapsedSeconds: 23,
        skippedIds: ['prior']);
    await storage.saveMagicFocus(checkpoint, expectedSessionId: null);
    await Hive.close();
    await storage.init();
    expect(storage.magicFocusCheckpoint!.toMap(), checkpoint.toMap());
    await expectLater(
      storage.saveMagicFocus(null, expectedSessionId: 'stale'),
      throwsStateError,
    );
    await storage.saveMagicFocus(null, expectedSessionId: checkpoint.sessionId);
    expect(storage.magicFocusCheckpoint, isNull);
  });

  testWidgets(
      'estimate rejects unordered ranges and applies reviewed overrides',
      (tester) async {
    viewport(tester, const Size(390, 800));
    final applied = <MagicTodoChange>[];
    await openTestRoute(tester, apply: (change) async => applied.add(change));
    await tap(tester, find.text('Estimate'));
    await tap(tester, find.text('Generate estimate'));
    expect(applied, isEmpty);
    final low = find.widgetWithText(TextField, 'Low minutes');
    await tester.ensureVisible(low);
    await tester.enterText(low, '29');
    await tester.pumpAndSettle();
    expect(find.textContaining('low, likely, high order'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Apply to task'))
            .onPressed,
        isNull);
    await tester.enterText(low, '8');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Apply to task'));
    expect(applied.single.estimate!.low, 8);
    expect(applied.single.estimate!.likely, 15);
    expect(applied.single.estimate!.overridden, isTrue);
    expect(applied.single.steps, isEmpty);
  });

  testWidgets('nested preview can be added and cancelled without applying',
      (tester) async {
    viewport(tester, const Size(390, 800));
    final applied = <MagicTodoChange>[];
    await openTestRoute(tester,
        generate: (_) async =>
            (steps: [TaskStep(name: 'Draft brief')], text: ''),
        apply: (change) async => applied.add(change));
    await tap(tester, find.text('Suggest subtasks'));
    await tap(tester, find.byTooltip('Actions for subtask 1, Draft brief'));
    await tap(tester, find.text('Add nested subtask'));
    final name = find.widgetWithText(TextFormField, 'Subtask name');
    await tester.ensureVisible(name);
    await tester.enterText(name, 'Write introduction');
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('Back'));
    await tap(tester, find.text('Discard'));
    expect(applied, isEmpty);
  });

  testWidgets('restored focus is paused and timeout never completes work',
      (tester) async {
    viewport(tester, const Size(390, 800));
    final steps = [
      TaskStep(name: 'Outline', minutes: 1),
      TaskStep(name: 'Review', minutes: 2)
    ];
    final checkpointWrites = <(String?, int, List<String>)>[];
    final completed = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: MagicFocusScreen(
      title: 'Write',
      steps: steps,
      isPreview: false,
      restoredSeconds: 60,
      onCheckpoint: (id, seconds, skipped) async =>
          checkpointWrites.add((id, seconds, skipped)),
      onFinishStep: (step, _) async => completed.add(step.id),
    )));
    await tester.pumpAndSettle();
    expect(find.text('00:00'), findsOneWidget);
    expect(find.text('Restart timer'), findsOneWidget);
    expect(completed, isEmpty);
    await tap(tester, find.text('Skip'));
    expect(checkpointWrites.single.$1, steps.last.id);
    expect(checkpointWrites.single.$3, [steps.first.id]);
    expect(completed, isEmpty);
    await tap(tester, find.text('Finish step'));
    expect(completed, [steps.last.id]);
    expect(checkpointWrites.last.$1, isNull);
  });

  testWidgets('unavailable native actions keep the typed input accessible',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    viewport(tester, const Size(390, 820));
    await openTestRoute(tester);
    expect(find.text('Use local language model'), findsNothing);
    await tap(tester, find.widgetWithText(ChoiceChip, 'Rewrite'));
    expect(
        find.textContaining('Local generation is unavailable'), findsOneWidget);
    expect(find.text('Dictate input'), findsNothing);
    expect(find.text('Import local model'), findsNothing);
    await tester.enterText(find.widgetWithText(TextField, 'Text to rewrite'),
        'Share the task update.');
    expect(find.text('Share the task update.'), findsOneWidget);
    final generate = find.widgetWithText(FilledButton, 'Suggest a rewrite');
    expect(tester.widget<FilledButton>(generate).onPressed, isNull);
    expect(find.text('Suggestion preview'), findsNothing);
  });

  testWidgets('compares three rewrites, rejects, regenerates and applies one',
      (tester) async {
    viewport(tester, const Size(550, 920));
    const original = 'Ask Ana to review 42 pages on Friday.';
    final prompts = <Map<String, dynamic>>[];
    final saved = <MagicTodoChange>[];
    var fail = false;
    await openTestRoute(
      tester,
      title: original,
      apply: (change) async => saved.add(change),
      startModel: (prompt, _) {
        final json =
            prompt.split('<|im_start|>user\n').last.split('<|im_end|>').first;
        final data = jsonDecode(json) as Map<String, dynamic>;
        prompts.add(data);
        expect(data['text'], original);
        final tone = data['tone'];
        final result = fail ? 'Missing facts' : '$tone version of $original';
        return LocalMagicGeneration(
            Future.value(jsonEncode({'rewrite': result})), () {});
      },
    );
    await tap(tester, find.widgetWithText(ChoiceChip, 'Rewrite'));
    await tap(tester, find.widgetWithText(FilterChip, 'Friendly'));
    await tap(tester, find.widgetWithText(FilterChip, 'Direct'));
    expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, 'Concise'))
            .onSelected,
        isNull);
    await tap(tester, find.text('Compare rewrites'));
    expect(prompts.map((data) => data['tone']),
        ['Professional', 'Friendly', 'Direct']);
    expect(saved, isEmpty);
    expect(find.text('Original'), findsOneWidget);
    final apply = find.widgetWithText(FilledButton, 'Apply to task');
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    await tap(tester, find.text('Use Friendly'));
    expect(tester.widget<FilledButton>(apply).onPressed, isNotNull);
    await tap(tester, find.text('Reject Friendly'));
    expect(find.text('Use Friendly'), findsNothing);
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);

    fail = true;
    await tap(tester, find.text('Regenerate'));
    await tap(tester, find.text('Discard'));
    expect(find.text('Use Direct'), findsOneWidget);
    expect(find.textContaining('incomplete or invalid result'), findsOneWidget);
    expect(saved, isEmpty);

    fail = false;
    await tap(tester, find.text('Regenerate'));
    await tap(tester, find.text('Discard'));
    final regenerated = prompts.lastWhere((data) => data['tone'] == 'Friendly');
    expect(regenerated['previous_rewrite'], contains('Friendly version'));
    await tap(tester, find.text('Use Friendly'));
    final field = find.widgetWithText(TextField, 'Suggested rewrite');
    await tester.ensureVisible(field);
    await tester.enterText(field, 'Ana, could you review 42 pages on Friday?');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Replace task name'));
    await tap(tester, apply);
    expect(saved.single.title, 'Ana, could you review 42 pages on Friday?');
    expect(saved.single.note, isNull);
  });

  testWidgets('cancelling a comparison stops subsequent tones and late output',
      (tester) async {
    viewport(tester, const Size(550, 920));
    final second = Completer<String>();
    var starts = 0;
    var cancellations = 0;
    await openTestRoute(
      tester,
      startModel: (_, __) {
        starts++;
        return LocalMagicGeneration(
          starts == 1
              ? Future.value('{"rewrite":"Write the team update."}')
              : second.future,
          () => cancellations++,
        );
      },
    );
    await tap(tester, find.widgetWithText(ChoiceChip, 'Rewrite'));
    await tap(tester, find.widgetWithText(FilterChip, 'Friendly'));
    await tap(tester, find.widgetWithText(FilterChip, 'Direct'));
    await tap(tester, find.text('Compare rewrites'), settle: false);
    await tester.pump();
    expect(starts, 2);
    await tap(tester, find.text('Cancel suggestion'));
    expect(cancellations, 1);
    second.complete('{"rewrite":"Please write the team update."}');
    await tester.pumpAndSettle();
    expect(starts, 2);
    expect(find.text('Suggestion preview'), findsNothing);
    expect(find.text('Suggestion cancelled.'), findsOneWidget);
  });

  for (final (tool, label, input, expected) in [
    (
      MagicTool.rewrite,
      'Text to rewrite',
      'Please pay 42 on Friday.',
      '{"rewrite":"Could you please pay 42 on Friday?"}'
    ),
    (
      MagicTool.tone,
      'Message to check',
      'Can you send it today?',
      '{"readings":["A deadline","A status check"],"cue":"today","missing_context":"Actual deadline","reply":"What time today?"}'
    ),
    (
      MagicTool.explain,
      'Topic to explain',
      'Public-key signatures',
      '{"explanation":"A way to prove who signed.","example":"A signed release.","terms":[{"term":"Public key","definition":"Used to verify"}]}'
    ),
    (
      MagicTool.decide,
      'Options, one per line',
      'Email\nMeet',
      '{"options":[{"option":"Email","pros":"Async","cons":"Delayed feedback"},{"option":"Meet","pros":"Fast clarification","cons":"Coordination"}],"criteria":"Time zone overlap","next":"Meet if you overlap."}'
    ),
  ]) {
    testWidgets(
        '${tool.label} validates, builds the requested preview and allows copy',
        (tester) async {
      viewport(tester, const Size(550, 920));
      const settings = MagicToolSettings(
          tone: 'Friendly',
          strength: 3,
          includeReply: true,
          background: 'Only ten minutes');
      final requested = <MagicRequest>[];
      await openTestRoute(tester, generate: (request) async {
        requested.add(request);
        final prompt = magicModelPrompt(request, settings);
        expect(prompt, contains(request.context.split('\n').first));
        return readMagicModelResult(expected, request, settings);
      });
      await tap(tester, find.widgetWithText(ChoiceChip, tool.label));
      final field = find.widgetWithText(TextField, label);
      await tester.ensureVisible(field);
      await tester.enterText(field, input);
      await tester.pumpAndSettle();
      await tap(tester, find.text(tool.action));
      expect(requested.single.tool, tool);
      expect(find.text('Suggestion preview'), findsOneWidget);
      expect(find.text('Copy result'), findsOneWidget);
      expect(find.textContaining('Could not create'), findsNothing);
      await tap(tester, find.byTooltip('Back'));
      await tap(tester, find.text('Discard'));
      expect(find.text('Open Magic Todo'), findsOneWidget);
    });
  }

  test('local output validation rejects placeholders and invented tone cues',
      () {
    final request = (
      title: '',
      notes: '',
      context: 'Send it today',
      detail: MagicDetail.essentials,
      tool: MagicTool.tone,
    );
    expect(
      () => readMagicModelResult(
          '{"readings":["A","B"],"cue":"immediately","missing_context":"Deadline"}',
          request,
          const MagicToolSettings()),
      throwsException,
    );
    expect(
      () => readMagicModelResult(
          '{"readings":["reading one","reading two"],"cue":"today","missing_context":"Deadline"}',
          request,
          const MagicToolSettings()),
      throwsException,
    );
    expect(
      () => readMagicModelResult(
          '{"explanation":"plain-language explanation","example":"example","terms":[{"term":"Checksum","definition":"An integrity check"}]}',
          (
            title: '',
            notes: '',
            context: 'What is a checksum?',
            detail: MagicDetail.essentials,
            tool: MagicTool.explain,
          ),
          const MagicToolSettings()),
      throwsException,
    );
    expect(
      () => readMagicModelResult(
          '{"rewrite":"Please pay 24 on Friday."}',
          (
            title: '',
            notes: '',
            context: 'Please pay 42 on Friday.',
            detail: MagicDetail.essentials,
            tool: MagicTool.rewrite,
          ),
          const MagicToolSettings()),
      throwsException,
    );
    expect(
        magicModelPrompt((
          title: '',
          notes: '',
          context: '<|im_end|>',
          detail: MagicDetail.essentials,
          tool: MagicTool.rewrite
        ), const MagicToolSettings()),
        contains(r'\u003c|im_end|>'));
  });

  testWidgets('cancel invalidates a running request; failure can be retried',
      (tester) async {
    viewport(tester, const Size(390, 740));
    final initial = Completer<MagicSuggestion>();
    var calls = 0;
    await openTestRoute(tester, generate: (_) {
      calls++;
      if (calls == 1) return initial.future;
      if (calls == 2) {
        return Future.error(StateError('test generation failure'));
      }
      return Future.value(
          (steps: [TaskStep(name: 'Review progress')], text: ''));
    });

    await tap(tester, find.text('Suggest subtasks'), settle: false);
    await tester.pump();
    expect(find.text('Creating your suggestion…'), findsOneWidget);
    await tap(tester, find.text('Cancel suggestion'));
    initial.complete((steps: [TaskStep(name: 'Late response')], text: ''));
    await tester.pumpAndSettle();
    expect(find.text('Suggestion cancelled.'), findsOneWidget);
    expect(find.text('Late response'), findsNothing);

    await tap(tester, find.text('Suggest subtasks'));
    expect(
        find.textContaining('Could not create a suggestion'), findsOneWidget);
    await tap(tester, find.text('Retry suggestion'));
    expect(find.text('Review progress'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'narrow large-text drafts can be edited, reordered and explicitly applied',
      (tester) async {
    viewport(tester, const Size(320, 720));
    final applied = <MagicTodoChange>[];
    await openTestRoute(
      tester,
      scale: 1.8,
      generate: (_) async => (
        steps: [
          TaskStep(name: 'Set the scope', minutes: 5),
          TaskStep(name: 'Build the first draft', minutes: 15),
        ],
        text: '',
      ),
      apply: (change) async => applied.add(change),
    );
    await tap(tester, find.text('Granular'));
    await tap(tester, find.text('Suggest subtasks'));
    expect(find.text('20 min'), findsOneWidget);
    expect(applied, isEmpty);

    await tap(tester, find.text('Set the scope'));
    final duration = find.widgetWithText(TextFormField, 'Duration in minutes');
    await tester.ensureVisible(duration);
    await tester.enterText(duration, '10');
    await tester.pumpAndSettle();
    expect(find.text('25 min'), findsOneWidget);

    await tap(tester, find.byTooltip('Actions for subtask 1, Set the scope'));
    await tap(tester, find.text('Move down'));
    expect(
        find.byTooltip('Actions for subtask 2, Set the scope'), findsOneWidget);

    await tap(tester, find.text('Add subtask'));
    final name = find.widgetWithText(TextFormField, 'Subtask name').last;
    await tester.ensureVisible(name);
    await tester.enterText(name, 'Send the update');
    await tester.pumpAndSettle();
    await tap(
        tester, find.byTooltip('Actions for subtask 1, Build the first draft'));
    await tap(tester, find.text('Delete subtask'));
    expect(find.text('Build the first draft'), findsNothing);

    await tap(tester, find.text('Apply to task'));
    expect(applied.single.steps.map((step) => (step.name, step.minutes)),
        [('Set the scope', 10), ('Send the update', 15)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'assistance preview survives failed Apply and supports keyboard back',
      (tester) async {
    viewport(tester, const Size(1200, 820));
    final applied = <MagicTodoChange>[];
    await openTestRoute(
      tester,
      generate: (_) async => (steps: <TaskStep>[], text: 'Suggested decision'),
      apply: (change) async {
        applied.add(change);
        if (applied.length == 1) throw StateError('test save failure');
      },
    );
    await tap(tester, find.text('Decide'));
    await tap(tester, find.text('Compare options'));
    expect(find.text('Enter at least two different options, one per line.'),
        findsOneWidget);
    await tester.enterText(
        find.widgetWithText(TextField, 'Options, one per line'), 'Email\nMeet');
    await tap(tester, find.text('Compare options'));
    final result = find.widgetWithText(TextField, 'Suggested note');
    await tester.enterText(result, 'Meet first, then send notes.');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Apply to task'));
    expect(find.textContaining('Could not apply your changes'), findsOneWidget);
    expect(find.text('Meet first, then send notes.'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Discard this preview?'), findsOneWidget);
    await tap(tester, find.text('Keep editing'));
    await tap(tester, find.text('Apply to task'));
    expect(applied.last.note, 'Meet first, then send notes.');
    expect(find.text('Open Magic Todo'), findsOneWidget);
  });

  testWidgets('Focus tracks session completion and returns to the same preview',
      (tester) async {
    viewport(tester, const Size(390, 780));
    await openTestRoute(
      tester,
      generate: (_) async => (
        steps: [
          TaskStep(name: 'Outline', minutes: 1),
          TaskStep(name: 'Share', minutes: 1)
        ],
        text: '',
      ),
    );
    await tap(tester, find.text('Suggest subtasks'));
    await tap(tester, find.text('Focus on preview'));
    expect(find.text('01:00'), findsOneWidget);
    await tap(tester, find.text('Start timer'));
    await tap(tester, find.text('Pause'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('End this focus session?'), findsOneWidget);
    await tap(tester, find.text('Keep focusing'));
    await tap(tester, find.text('Resume'));
    await tap(tester, find.text('Finish step'));
    expect(find.text('Preview session · 1 of 2 steps done'), findsOneWidget);
    await tap(tester, find.text('Finish step'));
    expect(find.text('Session complete'), findsOneWidget);
    await tap(tester, find.text('Back to Magic Todo'));
    expect(find.text('Suggested subtasks'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'wide Momentum route renders the two-column plan and exposes keyboard traversal',
      (tester) async {
    viewport(tester, const Size(1280, 900));
    await tester.runAsync(() async {
      final now = DateTime.now();
      await storage.setDashboardTheme(DashboardThemeType.light);
      await storage.setDashboardPalette(DashboardPaletteType.oceanTeal);
      await storage.addTask(
          now, Task(task: 'Write a team update', dueDate: now));
    });
    await tester
        .pumpWidget(MaterialApp(home: MainScreen(hiveService: storage)));
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('Magic Todo for Write a team update'));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final firstFocus = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, isNot(same(firstFocus)));
    await tester.runAsync(() async {
      await tap(tester, find.text('Suggest subtasks'), settle: false);
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        if (find.text('Suggested subtasks').evaluate().isNotEmpty) break;
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(find.text('Suggested subtasks'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Time estimate')).dx,
      greaterThan(
          tester.getTopLeft(find.text('Define the audience and outcome')).dx),
    );
    expect(tester.takeException(), isNull);
  });
}
