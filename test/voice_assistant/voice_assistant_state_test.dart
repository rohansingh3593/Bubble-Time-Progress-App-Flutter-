import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/fluttertemplates/ai/voice_assistant.dart';
import 'package:momentum/services/offline_voice_service.dart';

class _CaptureProbe implements VoiceCapture {
  @override
  final ValueNotifier<double> level = ValueNotifier<double>(0);
  final Object? startFailure;
  final Future<void>? pendingStart;
  final Future<String>? pendingTranscript;
  int cancellations = 0;
  int decodes = 0;
  bool disposed = false;

  _CaptureProbe({this.startFailure, this.pendingStart, this.pendingTranscript});

  @override
  Future<void> start() async {
    if (startFailure case final failure?) throw failure;
    await pendingStart;
  }

  @override
  Future<String> stopAndTranscribe({String language = ''}) async {
    decodes++;
    if (pendingTranscript case final pending?) return pending;
    return 'Add a test task';
  }

  @override
  Future<void> cancel() async => cancellations++;

  @override
  Future<void> dispose() async {
    disposed = true;
    level.dispose();
  }
}

Future<void> _mount(WidgetTester tester, _CaptureProbe capture,
    {required List<bool> busy, required List<String> transcripts}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: VoiceAssistant(
          capture: capture,
          onBusyChanged: busy.add,
          onTranscript: transcripts.add,
        ),
      ),
    ),
  ));
  await tester.tap(find.text('Record a command'));
  await tester.pump();
}

void main() {
  for (final (id, error, expected) in [
    (
      'VA_INIT_002',
      VoiceCaptureFailure(
          'This build does not include the offline speech model.'),
      'This build does not include the offline speech model.',
    ),
    (
      'VA_INIT_003',
      UnsupportedError('Unsupported capture platform'),
      'Offline recording is available on Android and Windows.',
    ),
  ]) {
    testWidgets('$id capture error returns to idle with an actionable message',
        (tester) async {
      final capture = _CaptureProbe(startFailure: error);
      final busy = <bool>[];
      final transcripts = <String>[];
      await _mount(tester, capture, busy: busy, transcripts: transcripts);
      expect(find.textContaining(expected), findsOneWidget);
      expect(find.text('Record a command'), findsOneWidget);
      expect(busy, [true, false]);
      expect(transcripts, isEmpty);
      expect(capture.decodes, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(capture.disposed, isTrue);
    });
  }

  testWidgets(
      'VA_LIFECYCLE_002 paused UI cancels without producing a transcript',
      (tester) async {
    final capture = _CaptureProbe();
    final busy = <bool>[];
    final transcripts = <String>[];
    await _mount(tester, capture, busy: busy, transcripts: transcripts);
    expect(find.text('Listening...'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(capture.cancellations, 1);
    expect(capture.decodes, 0);
    expect(transcripts, isEmpty);
    expect(busy, [true, false]);
    expect(find.text('Record a command'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(capture.disposed, isTrue);
  });

  testWidgets('VA_SPEECH_003 UI time limit requests one final decode',
      (tester) async {
    final capture = _CaptureProbe();
    final busy = <bool>[];
    final transcripts = <String>[];
    await _mount(tester, capture, busy: busy, transcripts: transcripts);
    await tester.pump(const Duration(seconds: 29));
    expect(capture.decodes, 0);
    expect(transcripts, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    expect(capture.decodes, 1);
    expect(transcripts, ['Add a test task']);
    expect(busy, [true, false]);
    expect(find.text('Listening...'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'voice preparation timeout unblocks typed input and ignores late start',
      (tester) async {
    final pending = Completer<void>();
    final capture = _CaptureProbe(pendingStart: pending.future);
    final busy = <bool>[];
    final transcripts = <String>[];
    await _mount(tester, capture, busy: busy, transcripts: transcripts);
    await tester.pump(const Duration(seconds: 61));
    expect(busy, [true, false]);
    expect(find.textContaining('timed out'), findsOneWidget);
    expect(capture.cancellations, 1);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Listening...'), findsNothing);
    expect(transcripts, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'backgrounding discards a transcription that is still in progress',
      (tester) async {
    final pending = Completer<String>();
    final capture = _CaptureProbe(pendingTranscript: pending.future);
    final busy = <bool>[];
    final transcripts = <String>[];
    await _mount(tester, capture, busy: busy, transcripts: transcripts);
    await tester.tap(find.textContaining('Stop recording'));
    await tester.pump();
    expect(capture.decodes, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    pending.complete('Late output must not be applied');
    await tester.pumpAndSettle();
    expect(capture.cancellations, 1);
    expect(busy, [true, false]);
    expect(transcripts, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('unexpected capture errors redact native details',
      (tester) async {
    final capture =
        _CaptureProbe(startFailure: StateError('private device path'));
    await _mount(tester, capture, busy: [], transcripts: []);
    expect(find.textContaining('private device path'), findsNothing);
    expect(find.textContaining('Check microphone access'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
