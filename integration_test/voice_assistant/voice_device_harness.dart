import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/fluttertemplates/ai/voice_assistant.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/quick_add_task_dialog.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

final auditDay = DateTime(2027, 4, 12);
final transcriptField = find.widgetWithText(TextField, 'Transcript');
final recordButton = find.text('Record a command');
final stopButton = find.text('Stop recording (maximum 30 seconds)');
final useCommandButton = find.text('Use in task form');

class VoiceDeviceHarness {
  final store = HiveService.instance;
  Directory? _directory;

  void register() {
    setUp(() async {
      expect(Platform.isAndroid, isTrue, reason: 'Select an Android device.');
      _directory =
          await (await getTemporaryDirectory()).createTemp('voice_qa_');
      Hive.init(_directory!.path);
      await store.init();
    });
    tearDown(() async {
      final directory = _directory;
      if (directory == null) return;
      await Hive.close();
      await directory.delete(recursive: true);
      _directory = null;
    });
  }

  List<Task> get tasks => store
      .getAllTasksByDate()
      .values
      .expand((tasks) => tasks)
      .where((task) => !store.isDailyJournalTask(task))
      .toList();

  Future<void> mount(WidgetTester tester, {Task? source}) async {
    await tester.pumpWidget(MaterialApp(
      key: UniqueKey(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              await showTaskFormDialog(
                context,
                date: auditDay,
                initialTask: source,
                actionLabel: source == null ? 'Add Task' : 'Save task',
                onSave: source == null
                    ? (task) => store.addTask(task.dueDate, task)
                    : (task) => store.saveTaskChanges(source, task),
              );
            },
            child: Text(source == null ? 'Open Add Task' : 'Open Edit Task'),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> openVoice(WidgetTester tester, {bool editing = false}) async {
    await tapVisible(
        tester, find.text(editing ? 'Open Edit Task' : 'Open Add Task'));
    await tester.pumpAndSettle();
    await tapVisible(
        tester, find.text(editing ? 'Update by voice' : 'Add by voice'));
    await tester.pumpAndSettle();
    expect(transcriptField, findsOneWidget);
  }

  Future<void> applyTyped(WidgetTester tester, String command) async {
    await tester.ensureVisible(transcriptField);
    await tester.enterText(transcriptField, command);
    await tapVisible(tester, useCommandButton);
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester, {bool editing = false}) async {
    await tapVisible(
        tester,
        find.widgetWithText(
            ElevatedButton, editing ? 'Save task' : 'Add Task'));
    await waitFor(tester, () => find.byType(AlertDialog).evaluate().isEmpty,
        'Task form did not close after saving. Check validation and Hive logs.');
    await tester.pumpAndSettle();
  }

  Future<void> reopenStore() async {
    await Hive.close();
    await store.init();
  }
}

Future<void> tapVisible(WidgetTester tester, Finder control) async {
  expect(control, findsOneWidget);
  await tester.ensureVisible(control);
  await tester.pump();
  await tester.tap(control);
}

Future<void> waitFor(
  WidgetTester tester,
  bool Function() ready,
  String failure, {
  Duration limit = const Duration(seconds: 12),
}) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < limit) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  if (ready()) return;
  fail(
      '$failure Waited ${elapsed.elapsedMilliseconds} ms. Assistant UI [${_assistantText(tester)}].');
}

String _assistantText(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(
        of: find.byType(VoiceAssistant), matching: find.byType(Text)))
    .map((text) => text.data)
    .whereType<String>()
    .join(' | ');

String readTranscript(WidgetTester tester) =>
    tester.widget<TextField>(transcriptField).controller!.text;

Future<int> startRealMic(WidgetTester tester, String id) async {
  final granted = await tester.runAsync(() async {
    final recorder = AudioRecorder();
    try {
      if (await recorder.hasPermission(request: false)) return true;
      debugPrint(
          'VA_OPERATOR $id Allow the Android microphone permission prompt.');
      return await recorder
          .hasPermission()
          .timeout(const Duration(seconds: 30));
    } finally {
      await recorder.dispose();
    }
  });
  expect(granted, isTrue,
      reason: '$id requires Android microphone permission.');

  final elapsed = Stopwatch()..start();
  await tapVisible(tester, recordButton);
  await tester.pump();
  await waitFor(
      tester,
      () =>
          stopButton.evaluate().isNotEmpty ||
          recordButton.evaluate().isNotEmpty,
      '$id remained in recorder preparation after permission was granted.',
      limit: const Duration(seconds: 60));
  expect(stopButton, findsOneWidget,
      reason:
          '$id returned to idle during startup. Assistant UI [${_assistantText(tester)}].');
  return elapsed.elapsedMilliseconds;
}
