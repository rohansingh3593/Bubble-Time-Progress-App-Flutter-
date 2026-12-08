import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:momentum/models/task_model.dart';

import 'voice_device_harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final app = VoiceDeviceHarness()..register();

  testWidgets(
      'VA_SPEECH_001 spoken update persists on the selected Android task',
      (tester) async {
    final original = Task(task: 'Voice audit original', dueDate: auditDay);
    await app.store.addTask(auditDay, original);
    await app.mount(tester, source: original);
    await app.openVoice(tester, editing: true);
    const expected = 'voice audit result';
    const id = 'VA_SPEECH_001';
    final capture = await hear(tester, id, 'Rename this task to $expected');
    final applied = await applyAndSave(tester, app, expected, editing: true);
    await app.reopenStore();
    expect(app.tasks, hasLength(1));
    expect(app.tasks.single.id, original.id);
    expect(app.tasks.single.task, expected);
    debugPrint('VA_METRIC $id $capture save_ms=$applied');
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('VA_SPEECH_002 silence auto-stops and never writes a task',
      (tester) async {
    await app.mount(tester);
    await app.openVoice(tester);
    debugPrint(
        'VA_OPERATOR VA_SPEECH_002 Keep the room quiet until the timeout.');
    final startMs = await startRealMic(tester, 'VA_SPEECH_002');
    final listening = Stopwatch()..start();
    await waitFor(tester, () => stopButton.evaluate().isEmpty,
        'VA_SPEECH_002 kept recording beyond the 30-second limit.',
        limit: const Duration(seconds: 35));
    final stoppedMs = listening.elapsedMilliseconds;
    expect(stoppedMs, greaterThanOrEqualTo(28500),
        reason: 'Recording stopped early without operator input.');
    await waitFor(tester, () => recordButton.evaluate().isNotEmpty,
        'VA_SPEECH_002 did not return to idle after auto-stop.',
        limit: const Duration(seconds: 60));
    expect(find.textContaining('No clear speech detected'), findsOneWidget,
        reason: 'Silence must produce an explicit no-speech result.');
    expect(readTranscript(tester), isEmpty);
    expect(app.tasks, isEmpty);
    debugPrint('VA_METRIC VA_SPEECH_002 init_ms=$startMs stop_ms=$stoppedMs '
        'auto_stop_to_idle_ms=${listening.elapsedMilliseconds}');
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets(
      'VA_PERFORMANCE_001 saves 20 consecutive live microphone commands',
      (tester) async {
    const titles = [
      'blue notebook',
      'green folder',
      'red marker',
      'white paper',
      'yellow pencil',
      'silver pen',
      'orange eraser',
      'purple ruler',
      'black binder',
      'brown envelope',
      'morning walk',
      'evening jog',
      'fresh coffee',
      'cold water',
      'lemon tea',
      'apple juice',
      'garden hose',
      'kitchen timer',
      'office chair',
      'desk lamp',
    ];
    await app.mount(tester);
    for (final (index, title) in titles.indexed) {
      final attempt = index + 1;
      final id = 'VA_PERFORMANCE_001/$attempt';
      await app.openVoice(tester);
      final capture = await hear(tester, id, 'Add $title for ten minutes');
      final applied = await applyAndSave(tester, app, title);
      expect(app.tasks, hasLength(attempt), reason: '$id wrong task count.');
      final task = app.tasks.singleWhere((item) => item.task == title);
      expect(task.estimatedMinutes, 10, reason: '$id wrong duration.');
      debugPrint('VA_METRIC $id $capture save_ms=$applied');
    }
    await app.reopenStore();
    expect(app.tasks.map((task) => task.task), unorderedEquals(titles));
    expect(app.tasks.map((task) => task.id).toSet(), hasLength(titles.length));
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 15)));
}

Future<String> hear(WidgetTester tester, String id, String prompt) async {
  debugPrint('VA_OPERATOR $id Get ready. Allow microphone access if prompted.');
  final startMs = await startRealMic(tester, id);
  debugPrint('VA_OPERATOR $id SPEAK NOW within 8 seconds: $prompt');
  var heardSignal = false;
  for (var i = 0; i < 32; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    heardSignal |= find.text('Sound detected').evaluate().isNotEmpty;
  }
  expect(stopButton, findsOneWidget,
      reason: '$id left listening unexpectedly.');
  final decoding = Stopwatch()..start();
  await tapVisible(tester, stopButton);
  await waitFor(tester, () => recordButton.evaluate().isNotEmpty,
      '$id did not finish native transcription.',
      limit: const Duration(seconds: 60));
  expect(heardSignal, isTrue,
      reason: '$id saw no acoustic input on the meter.');
  expect(readTranscript(tester).trim().isNotEmpty, isTrue,
      reason: '$id produced no final transcript. Inspect microphone privacy, '
          'recording volume and native decoder logs.');
  return 'init_ms=$startMs decode_ms=${decoding.elapsedMilliseconds}';
}

Future<int> applyAndSave(
    WidgetTester tester, VoiceDeviceHarness app, String title,
    {bool editing = false}) async {
  await tapVisible(tester, useCommandButton);
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget,
      reason: 'The final transcript failed task command validation.');
  expect(find.widgetWithText(TextField, title), findsOneWidget,
      reason: 'Voice did not fill the expected synthetic title "$title". '
          'Inspect the transcript on the device before attempting to save.');
  final saving = Stopwatch()..start();
  await app.save(tester, editing: editing);
  return saving.elapsedMilliseconds;
}
