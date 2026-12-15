import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/constants/dashboard_themes.dart';
import 'package:momentum/main.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/magic_todo/magic_focus_screen.dart';
import 'package:momentum/screens/magic_todo/magic_todo_screen.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/magic_todo.dart';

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
    required Future<MagicSuggestion> Function(MagicRequest) generate,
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

  test(
      'five breakdown levels and four assistance tools return editable content',
      () async {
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
    for (final tool in MagicTool.values.skip(1)) {
      final result = await generateMagicSuggestion((
        title: request.title,
        notes: request.notes,
        context: tool == MagicTool.decide
            ? 'Email the update\nDiscuss it live'
            : 'Please respond ASAP!',
        detail: request.detail,
        tool: tool,
      ));
      expect(result.text, isNotEmpty);
      expect(result.steps, isEmpty);
      if (tool == MagicTool.rewrite) expect(result.text, 'Write a team update');
      if (tool == MagicTool.tone) {
        expect(result.text, contains('as soon as feasible'));
      }
      if (tool == MagicTool.explain) {
        expect(result.text, contains('Start here'));
      }
      if (tool == MagicTool.decide) {
        expect(result.text, contains('Discuss it live'));
      }
    }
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
