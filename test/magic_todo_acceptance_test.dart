import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/magic_todo/magic_dictation_dialog.dart';
import 'package:momentum/screens/magic_todo/magic_focus_screen.dart';
import 'package:momentum/screens/magic_todo/magic_todo_screen.dart';
import 'package:momentum/services/magic_todo.dart';
import 'package:momentum/services/offline_voice_service.dart';

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _input(WidgetTester tester, Finder target, String value) async {
  await tester.ensureVisible(target);
  await tester.enterText(target, value);
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'W01 empty task and duplicate options are blocked before inference',
      (tester) async {
    var requests = 0;
    await tester.pumpWidget(MaterialApp(
      home: MagicTodoScreen(
        title: '',
        notes: '',
        savedSteps: const [],
        minutes: 15,
        generate: (_) async {
          requests++;
          return (steps: <TaskStep>[], text: 'Unused fixture');
        },
      ),
    ));
    await _tap(tester, find.text('Suggest subtasks'));
    expect(find.text('Enter a task name to continue.'), findsOneWidget);
    await _tap(tester, find.widgetWithText(ChoiceChip, 'Decide'));
    final input = find.widgetWithText(TextField, 'Options, one per line');
    await _input(tester, input, '1. Email\n2. email');
    await _tap(tester, find.text('Compare options'));
    expect(tester.widget<TextField>(input).decoration!.errorText,
        'Enter at least two different options, one per line.');
    await _input(
        tester, input, List.generate(7, (i) => 'Option $i').join('\n'));
    await _tap(tester, find.text('Compare options'));
    expect(tester.widget<TextField>(input).decoration!.errorText,
        'Use up to six options of 180 characters each.');
    expect(requests, 0);
  });

  testWidgets('W02 invalid estimate stays editable and cannot apply',
      (tester) async {
    final changes = <MagicTodoChange>[];
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      home: Builder(
          builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => MagicTodoScreen(
                      title: 'Test the release',
                      notes: '',
                      minutes: 40,
                      savedSteps: const [],
                      allowBreakdown: false,
                      recurring: true,
                      onApply: (change) async => changes.add(change),
                    ),
                  )),
                  child: const Text('Open estimate'),
                ),
              )),
    ));
    await _tap(tester, find.text('Open estimate'));
    expect(find.widgetWithText(ChoiceChip, 'Break Down'), findsNothing);
    expect(Theme.of(tester.element(find.text('Time estimate'))).brightness,
        Brightness.dark);
    await _tap(tester, find.text('Generate estimate'));
    final likely = find.widgetWithText(TextField, 'Likely minutes');
    final assumptions = find.widgetWithText(TextField, 'Assumptions');
    final apply = find.widgetWithText(FilledButton, 'Apply to task');
    expect(tester.widget<TextField>(likely).controller!.text, '40');
    await _input(tester, likely, '61');
    expect(find.textContaining('Use 1–72,000 minutes'), findsOneWidget);
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    await _input(tester, likely, '45');
    await _input(tester, assumptions, ' ');
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    await _input(tester, assumptions, 'Reviewed with the team');
    await _tap(tester, apply);
    expect(changes.single.estimate!.likely, 45);
    expect(changes.single.estimate!.overridden, isTrue);
    expect(changes.single.estimate!.assumptions, 'Reviewed with the team');
    expect(changes.single.steps, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('W03 suggestions respect remaining capacity and validate edits',
      (tester) async {
    late MagicTodoChange result;
    final saved = List.generate(
      49,
      (index) => TaskStep(id: 'saved-$index', name: 'Saved $index'),
    );
    await tester.pumpWidget(MaterialApp(
      home: MagicTodoScreen(
        title: 'Produce a checklist',
        notes: '',
        minutes: 15,
        savedSteps: saved,
        generate: (_) async => (
          steps: [
            TaskStep(id: 'first', name: 'First suggestion'),
            TaskStep(id: 'second', name: 'Second suggestion'),
          ],
          text: '',
        ),
        onApply: (change) async => result = change,
      ),
    ));
    await _tap(tester, find.text('Suggest subtasks'));
    expect(find.text('First suggestion'), findsOneWidget);
    expect(find.text('Second suggestion'), findsNothing);
    await _tap(
        tester, find.byTooltip('Actions for subtask 1, First suggestion'));
    expect(find.text('Add nested subtask'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('First suggestion'));
    final duration = find.widgetWithText(TextFormField, 'Duration in minutes');
    final name = find.widgetWithText(TextFormField, 'Subtask name');
    final apply = find.widgetWithText(FilledButton, 'Apply to task');
    await _input(tester, duration, '1441');
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    await _input(tester, duration, '1');
    await _input(tester, name, ' ');
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    await _input(tester, name, '  Corrected step  ');
    await _tap(tester, apply);
    expect(result.steps.map((step) => (step.id, step.name, step.minutes)),
        [('first', 'Corrected step', 1)]);
  });

  testWidgets('W04 background waits for an in-flight focus checkpoint',
      (tester) async {
    final pending = Completer<void>();
    final checkpoints = <(String?, int, List<String>)>[];
    final completion = <(String, int?)>[];
    final started = tester.binding.clock.now();
    await tester.pumpWidget(MaterialApp(
      home: MagicFocusScreen(
        title: 'Focus on the brief',
        steps: [
          TaskStep(id: 'brief', name: 'Outline', minutes: 2),
          TaskStep(id: 'review', name: 'Review', minutes: 3),
        ],
        isPreview: false,
        monotonicElapsed: () => tester.binding.clock.now().difference(started),
        onCheckpoint: (id, elapsed, skipped) async {
          checkpoints.add((id, elapsed, skipped));
          if (checkpoints.length == 1) await pending.future;
        },
        onFinishStep: (step, actual) async => completion.add((step.id, actual)),
      ),
    ));
    expect(find.text('Ready to start · 2 min planned'), findsOneWidget);
    final start = find.text('Start timer');
    await tester.ensureVisible(start);
    await tester.pump();
    await tester.tap(start);
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('01:54'), findsOneWidget);
    expect(find.text('Timer running · 2 min planned'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(checkpoints.map((value) => value.$2), [0]);
    pending.complete();
    await tester.pump();
    expect(checkpoints.map((value) => value.$2), [0, 6]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 10));
    expect(find.text('01:54'), findsOneWidget);
    expect(find.text('Timer paused · 2 min planned'), findsOneWidget);
    expect(find.text('Resume'), findsOneWidget);
    await _tap(tester, find.text('Finish step'));
    expect(completion, [('brief', 1)]);
    expect(find.text('03:00'), findsOneWidget);
    expect(checkpoints.last.$1, 'review');
    expect(checkpoints.last.$2, 0);
  });

  testWidgets('W05 repeated Apply owns one write while the outcome is pending',
      (tester) async {
    final pending = Completer<void>();
    final writes = <MagicTodoChange>[];
    await tester.pumpWidget(MaterialApp(
      home: Builder(
          builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => MagicTodoScreen(
                      title: 'Prepare a briefing',
                      notes: '',
                      minutes: 15,
                      savedSteps: const [],
                      generate: (_) async => (
                        steps: [
                          TaskStep(id: 'brief', name: 'Write the briefing')
                        ],
                        text: '',
                      ),
                      onApply: (change) async {
                        writes.add(change);
                        await pending.future;
                      },
                    ),
                  )),
                  child: const Text('Review task'),
                ),
              )),
    ));
    await _tap(tester, find.text('Review task'));
    await _tap(tester, find.text('Suggest subtasks'));
    final apply = find.text('Apply to task');
    await tester.ensureVisible(apply);
    await tester.pump();
    await tester.tap(apply);
    await tester.tap(apply);
    await tester.pump(const Duration(seconds: 10));
    expect(writes.single.steps.single.id, 'brief');
    expect(find.text('Save pending'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('Write the briefing'), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    expect(find.text('Review task'), findsOneWidget);
  });

  testWidgets('W06 dictation retries silence and returns the next transcript',
      (tester) async {
    final capture = _SyntheticCapture();
    addTearDown(capture.level.dispose);
    String? transcript;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
          builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    transcript =
                        await showMagicDictation(context, capture: capture);
                  },
                  child: const Text('Open dictation'),
                ),
              )),
    ));
    await _tap(tester, find.text('Open dictation'));
    Future<void> recordAndStop() async {
      await tester.tap(find.text('Record'));
      await tester.pump();
      await tester.tap(find.text('Stop and transcribe'));
      await tester.pumpAndSettle();
    }

    await recordAndStop();
    expect(find.textContaining('No speech detected'), findsOneWidget);
    expect(transcript, isNull);
    await recordAndStop();
    expect(transcript, 'Outline the release notes');
    expect(find.text('Dictate input'), findsNothing);
    expect(capture.starts, 2);
    expect(capture.disposals, 1);
  });

  testWidgets('W07 choosing and skipping use the new step ID and duration',
      (tester) async {
    final checkpoints = <(String?, int, List<String>)>[];
    final completions = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: MagicFocusScreen(
        title: 'Prepare release',
        steps: [
          TaskStep(id: 'notes', name: 'Write notes', minutes: 2),
          TaskStep(id: 'files', name: 'Review files', minutes: 5),
        ],
        isPreview: false,
        onCheckpoint: (id, elapsed, skipped) async =>
            checkpoints.add((id, elapsed, skipped)),
        onFinishStep: (step, _) async => completions.add(step.id),
      ),
    ));
    await _tap(tester, find.text('Choose next step'));
    await _tap(tester, find.widgetWithText(SimpleDialogOption, 'Review files'));
    expect(find.text('05:00'), findsOneWidget);
    expect(checkpoints.single.$1, 'files');
    expect(checkpoints.single.$2, 0);
    expect(checkpoints.single.$3, isEmpty);
    await _tap(tester, find.text('Skip'));
    expect(find.text('02:00'), findsOneWidget);
    expect(checkpoints.last.$1, 'notes');
    expect(checkpoints.last.$2, 0);
    expect(checkpoints.last.$3, ['files']);
    expect(completions, isEmpty);
  });

  testWidgets('W08 stale apply retains a copyable preview and blocks retry',
      (tester) async {
    var commits = 0;
    await tester.pumpWidget(MaterialApp(
      home: MagicTodoScreen(
        title: 'Write notes',
        notes: '',
        savedSteps: const [],
        minutes: 10,
        generate: (_) async => (
          steps: [TaskStep(id: 'outline', name: 'Outline')],
          text: '',
        ),
        onApply: (_) async {
          commits++;
          throw const MagicApplyConflict();
        },
      ),
    ));
    await _tap(tester, find.text('Suggest subtasks'));
    final apply = find.widgetWithText(FilledButton, 'Apply to task');
    await _tap(tester, apply);
    expect(
        find.textContaining('The task was removed or changed'), findsOneWidget);
    expect(find.text('Outline'), findsOneWidget);
    expect(find.text('Copy preview'), findsOneWidget);
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    expect(commits, 1);
  });
}

class _SyntheticCapture implements VoiceCapture {
  @override
  final ValueNotifier<double> level = ValueNotifier<double>(0);
  int starts = 0;
  int disposals = 0;

  @override
  Future<void> start() async {
    starts++;
  }

  @override
  Future<String> stopAndTranscribe({String language = ''}) async =>
      starts == 1 ? ' ' : 'Outline the release notes';

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {
    disposals++;
  }
}
