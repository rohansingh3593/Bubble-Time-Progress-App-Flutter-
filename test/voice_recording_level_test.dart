import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/services/offline_voice_service.dart';
import 'package:record/record.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PCM meter reports silence and scales with actual audio energy', () {
    Uint8List pcm(int amplitude) {
      final data = ByteData(320);
      for (var i = 0; i < 160; i++) {
        data.setInt16(i * 2, i.isEven ? amplitude : -amplitude, Endian.little);
      }
      return data.buffer.asUint8List();
    }

    expect(pcmRecordingLevel(Uint8List(0)), 0);
    expect(pcmRecordingLevel(Uint8List(1)), 0);
    expect(pcmRecordingLevel(pcm(0)), 0);
    expect(pcmRecordingLevel(pcm(1)), 0);
    final quiet = pcmRecordingLevel(pcm(100));
    final speech = pcmRecordingLevel(pcm(4000));
    expect(quiet, greaterThan(0));
    expect(speech, greaterThan(quiet));
    expect(pcmRecordingLevel(pcm(32767)), closeTo(1, 0.001));
  });

  test('short or inaudible PCM cannot reach native model loading', () {
    final short = ByteData(1279 * 2 + 1);
    final quiet = ByteData(16000 * 2);
    for (var i = 0; i < 1279; i++) {
      short.setInt16(i * 2, i.isEven ? 4096 : -4096, Endian.little);
    }
    for (var i = 0; i < 16000; i++) {
      quiet.setInt16(i * 2, i.isEven ? 327 : -327, Endian.little);
    }
    for (final pcm in [short, quiet]) {
      expect(
        // The request omits a model path so accidental decoding fails the test.
        transcribeOfflinePcm({'pcm': pcm.buffer.asUint8List()}),
        isEmpty,
      );
    }
  });

  test('recorder rejects overlapping starts and releases a denied capture',
      () async {
    final original = RecordPlatform.instance;
    final recorder = _DeniedRecorder();
    RecordPlatform.instance = recorder;
    addTearDown(() => RecordPlatform.instance = original);

    final service = OfflineVoiceService();
    addTearDown(service.dispose);
    final initial = service.start();
    expect(
      service.start,
      throwsA(isA<VoiceCaptureFailure>().having(
        (failure) => failure.message,
        'message',
        contains('still finishing'),
      )),
    );
    final recordingPlatform = Platform.isAndroid || Platform.isWindows;
    await expectLater(
      initial,
      throwsA(isA<VoiceCaptureFailure>().having(
        (failure) => failure.message,
        'message',
        contains(recordingPlatform
            ? 'Microphone permission'
            : 'available on Android and Windows'),
      )),
    );
    expect(await service.stopAndTranscribe(), isEmpty);
    expect(service.level.value, 0);
    expect(service.interrupted.value, isFalse);

    await service.cancel();
    await service.dispose();
    await service.dispose();
    expect(recorder.calls.map((call) => call.method), [
      'create',
      if (recordingPlatform) 'hasPermission',
      'dispose',
    ]);
    expect(recorder.calls.map((call) => call.id).toSet(), hasLength(1));
    await expectLater(
      service.start(),
      throwsA(isA<VoiceCaptureFailure>().having(
        (failure) => failure.message,
        'message',
        contains('has been closed'),
      )),
    );
  });
}

class _DeniedRecorder extends RecordPlatform {
  final calls = <({String method, String id})>[];

  @override
  Future<void> create(String recorderId) async {
    calls.add((method: 'create', id: recorderId));
  }

  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async {
    calls.add((method: 'hasPermission', id: recorderId));
    return false;
  }

  @override
  Future<void> dispose(String recorderId) async {
    calls.add((method: 'dispose', id: recorderId));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
