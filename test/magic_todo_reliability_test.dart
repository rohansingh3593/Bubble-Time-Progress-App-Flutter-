import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/main.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/magic_todo/magic_dictation_dialog.dart';
import 'package:momentum/screens/magic_todo/magic_focus_screen.dart';
import 'package:momentum/screens/magic_todo/magic_todo_screen.dart';
import 'package:momentum/services/hive_migration_backup.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/local_recovery.dart';
import 'package:momentum/services/magic_local_model.dart';
import 'package:momentum/services/magic_local_model_native.dart' as native;
import 'package:momentum/services/magic_model_tools.dart';
import 'package:momentum/services/magic_todo.dart';
import 'package:momentum/services/offline_voice_service.dart';
import 'package:momentum/services/voice_task_parser.dart';

void main() {
  testWidgets('failed startup is redacted and can be retried once',
      (tester) async {
    var starts = 0;
    final retry = Completer<void>();
    await tester.pumpWidget(MomentumStartup(
      initialize: () async {
        if (++starts == 1) throw StateError('private startup details');
        await retry.future;
      },
      buildApp: () => const MaterialApp(home: Text('Ready')),
    ));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('could not open your local data'), findsOneWidget);
    expect(find.textContaining('private startup details'), findsNothing);
    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    button.onPressed!();
    button.onPressed!();
    await tester.pump();
    expect(starts, 2);
    retry.complete();
    await tester.pumpAndSettle();
    expect(find.text('Ready'), findsOneWidget);
  });

  testWidgets(
      'slow startup resolves its spinner without overlapping Hive opens',
      (tester) async {
    final startup = Completer<void>();
    await tester.pumpWidget(MomentumStartup(
      initialize: () => startup.future,
      buildApp: () => const MaterialApp(home: Text('Ready')),
      waitLimit: const Duration(seconds: 1),
    ));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('taking longer'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    startup.completeError(const HiveSchemaVersionException());
    await tester.pumpAndSettle();
    expect(find.textContaining('compatible Momentum version'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });

  test('failed backup leaves the old schema and closes the database for retry',
      () async {
    final folder = await Directory.systemTemp.createTemp('magic_migration_');
    addTearDown(() async {
      await Hive.close();
      await folder.delete(recursive: true);
    });
    Hive.init(folder.path);
    final box = await Hive.openBox<List>('tasksBox');
    await box.put('__meta_schema_version__', [1]);
    final original = File(box.path!);
    await box.close();
    final before = await original.readAsBytes();
    final blocker =
        await Directory('${original.path}.before-schema-1.backup.pending')
            .create();

    await expectLater(
        HiveService.instance.init(), throwsA(isA<HiveMigrationException>()));
    expect(Hive.isBoxOpen('tasksBox'), isFalse);
    expect(await original.readAsBytes(), before);

    await blocker.delete();
    await HiveService.instance.init();
    expect(Hive.box<List>('tasksBox').get('__meta_schema_version__'), [5]);
  });

  test('full-volume errors use a fixed recovery message', () {
    final error = FileSystemException('private details', 'private path',
        OSError('device full', Platform.isWindows ? 112 : 28));
    expect(localWriteMessage(error, 'unexpected'), storageFullMessage);
  });

  test('typed input can be reopened from Hive and stays scoped to its task',
      () async {
    final folder = await Directory.systemTemp.createTemp('magic_draft_');
    addTearDown(() async {
      await Hive.close();
      await folder.delete(recursive: true);
    });
    final storage = HiveService.instance;
    Hive.init(folder.path);
    await storage.init();
    await storage.saveMagicInputDraft('task:a',
        tool: 'rewrite',
        title: 'Current task',
        input: 'Typed input',
        background: '');
    await Hive.close();

    Hive.init(folder.path);
    await storage.init();
    expect(storage.magicInputDraft('task:b'), isNull);
    expect(storage.magicInputDraft('task:a')?.input, 'Typed input');
    await storage.clearMagicInputDraft('task:b');
    expect(storage.magicInputDraft('task:a')?.input, 'Typed input');
    await storage.clearMagicInputDraft('task:a');
    expect(storage.magicInputDraft('task:a'), isNull);
  });

  test('empty, malformed and unsupported requests use safe messages', () {
    const request = (
      title: 'Draft report',
      notes: '',
      context: 'Private text',
      detail: MagicDetail.essentials,
      tool: MagicTool.rewrite
    );
    for (final (output, phrase) in [
      ('', 'empty result'),
      ('untrusted private response', 'invalid result'),
      ('{"rewrite":23}', 'invalid result')
    ]) {
      expect(
        () => readMagicModelResult(output, request, const MagicToolSettings()),
        throwsA(isA<MagicModelException>()
            .having((error) => error.message, 'message', contains(phrase))),
      );
    }
    expect(
      () => VoiceTaskParser()
          .parse('Delete my entire calendar', now: DateTime(2026, 12, 17)),
      throwsA(isA<FormatException>()),
    );
  });

  test(
      'inference checks missing and corrupt files and holds the native lock after timeout',
      () async {
    final folder = await Directory.systemTemp.createTemp('magic_runtime_');
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/model.gguf');
    final worker = Completer<String>();
    final entered = Completer<void>();
    final cancellations = <int>[];
    var calls = 0;
    final model = native.MagicLocalModel.withRuntime(
      model: file,
      worker: (_) async {
        if (++calls > 1) throw StateError('private initialization details');
        entered.complete();
        return worker.future;
      },
      cancel: cancellations.add,
      timeout: const Duration(milliseconds: 200),
    );
    Matcher message(String text) => isA<MagicModelException>()
        .having((error) => error.message, 'message', contains(text));

    await expectLater(model.start('prompt', grammar: 'grammar').result,
        throwsA(message('Import a supported')));
    await file.writeAsBytes([0, 1, 2]);
    await expectLater(model.start('prompt', grammar: 'grammar').result,
        throwsA(message('incomplete or corrupt')));

    LocalMagicGeneration startWorker() =>
        model.start('prompt', grammar: 'grammar', testModelPath: file.path);
    final work = startWorker();
    final timedOut = expectLater(work.result, throwsA(message('timed out')));
    await entered.future;
    await timedOut;
    expect(cancellations, hasLength(1));
    expect(
        startWorker, throwsA(message('Wait for the current model operation')));
    worker.complete('late output');
    await Future<void>.delayed(Duration.zero);
    await expectLater(
        startWorker().result, throwsA(message('offline model could not run')));
  });

  testWidgets('permission denial can recover and backgrounding stops capture',
      (tester) async {
    final capture = _FaultyCapture();
    addTearDown(capture.level.dispose);
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return TextButton(
        onPressed: () => showMagicDictation(context, capture: capture),
        child: const Text('Dictate'),
      );
    })));
    await tester.tap(find.text('Dictate'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Record'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Enable it in device settings'), findsOneWidget);
    await tester.tap(find.text('Record'));
    await tester.pump();
    expect(find.text('Stop and transcribe'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();
    expect(capture.cancels, 1);
    expect(find.textContaining('interrupted'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(capture.disposals, 1);
  });

  testWidgets('a late dictation result cannot close the route under the dialog',
      (tester) async {
    final transcript = Completer<String>();
    final capture = _FaultyCapture(transcript: transcript.future)..starts = 1;
    addTearDown(capture.level.dispose);
    final results = <String?>[];
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        return TextButton(
          onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (routeContext) => Scaffold(
                body: TextButton(
              onPressed: () async => results.add(
                  await showMagicDictation(routeContext, capture: capture)),
              child: const Text('Open dictation'),
            )),
          )),
          child: const Text('Open task editor'),
        );
      }),
    ));
    await tester.tap(find.text('Open task editor'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open dictation'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Record'));
    await tester.pump();
    await tester.tap(find.text('Stop and transcribe'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    transcript.complete('Discard this late transcription');
    await tester.pumpAndSettle();
    expect(find.text('Open dictation'), findsOneWidget);
    expect(results, [null]);
    expect(capture.disposals, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('suggestion times out, skips double taps and ignores late output',
      (tester) async {
    final work = Completer<MagicSuggestion>();
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
      home: MagicTodoScreen(
        title: 'Retain this input',
        notes: '',
        savedSteps: const [],
        minutes: 10,
        generate: (_) {
          calls++;
          return work.future;
        },
      ),
    ));
    final action = find.text('Suggest subtasks');
    await tester.ensureVisible(action);
    await tester.pump();
    await tester.tap(action);
    await tester.tap(action);
    await tester.pump(const Duration(seconds: 15));
    expect(calls, 1);
    expect(find.textContaining('suggestion timed out'), findsOneWidget);
    expect(find.text('Retain this input'), findsOneWidget);
    expect(find.text('Cancel suggestion'), findsNothing);
    work.complete((steps: [TaskStep(name: 'Ignore late output')], text: ''));
    await tester.pumpAndSettle();
    expect(find.text('Ignore late output'), findsNothing);
  });

  testWidgets('retries focus advance without writing a completed step twice',
      (tester) async {
    var completions = 0;
    var checkpoints = 0;
    await tester.pumpWidget(MaterialApp(
        home: MagicFocusScreen(
      title: 'Task',
      steps: [TaskStep(name: 'Step', minutes: 1)],
      isPreview: false,
      onFinishStep: (_, __) async {
        completions++;
      },
      onCheckpoint: (_, __, ___) async {
        if (++checkpoints == 1) throw StateError('write failed');
      },
    )));
    await tester.ensureVisible(find.text('Finish step'));
    await tester.tap(find.text('Finish step'));
    await tester.pumpAndSettle();
    expect(find.textContaining('The subtask was saved'), findsOneWidget);
    await tester.ensureVisible(find.text('Retry advance'));
    await tester.tap(find.text('Retry advance'));
    await tester.pumpAndSettle();
    expect(completions, 1);
    expect(checkpoints, 2);
    expect(find.text('Session complete'), findsOneWidget);
  });
}

class _FaultyCapture implements VoiceCapture {
  _FaultyCapture({this.transcript});

  final Future<String>? transcript;
  @override
  final ValueNotifier<double> level = ValueNotifier<double>(0);
  var starts = 0;
  var cancels = 0;
  var disposals = 0;

  @override
  Future<void> start() async {
    if (++starts == 1) {
      throw VoiceCaptureFailure(
          'Microphone permission is needed. Enable it in device settings, or type your input.');
    }
  }

  @override
  Future<String> stopAndTranscribe({String language = ''}) async =>
      await transcript ?? '';

  @override
  Future<void> cancel() async {
    cancels++;
  }

  @override
  Future<void> dispose() async {
    disposals++;
  }
}
