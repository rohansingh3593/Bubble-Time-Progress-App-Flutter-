import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/services/offline_voice_service.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'task_workload.dart';

void main() {
  for (final count in volumes) {
    test('$count tasks in the Windows Flutter test process', () async {
      final directory = await Directory.systemTemp.createTemp('magic_perf_');
      addTearDown(() async {
        await Hive.close();
        await directory.delete(recursive: true);
      });
      final workload = TaskWorkload(count, directory.path);
      await workload.seed();
      await workload.runStorage();
      workload.report();
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  test('Windows native speech decoder, fixed 6.625 second PCM sample',
      () async {
    final configFile = File('.dart_tool/package_config.json').absolute;
    final config = jsonDecode(await configFile.readAsString()) as Map;
    final package = (config['packages'] as List)
        .cast<Map>()
        .singleWhere((p) => p['name'] == 'sherpa_onnx_windows');
    final root =
        configFile.uri.resolve(package['rootUri'] as String).toFilePath();
    final arch = Platform.version.contains('arm64') ? 'arm64' : 'x64';
    final libraries = '$root/windows/$arch';
    DynamicLibrary.open('$libraries/onnxruntime.dll');
    sherpa.initBindings(libraries);
    final pcm = await File('.dart_tool/voice_model/sample.pcm').readAsBytes();
    expect(pcm.length, 212000);
    final input = <String, Object>{
      'path': Directory('assets/offline_voice').absolute.path,
      'pcm': pcm,
      'language': 'en',
    };
    final samples = <int>[];
    String? expected;
    for (var i = 0; i < 12; i++) {
      final clock = Stopwatch()..start();
      final text = transcribeOfflinePcm(input);
      samples.add(clock.elapsedMicroseconds);
      expect(text.trim().split(RegExp(r'\s+')).length, greaterThan(3));
      expected ??= text;
      expect(text, expected);
    }
    emit({'count': 0, 'metric': 'speech_decode', 'values': samples});
  },
      skip: !const bool.fromEnvironment('MAGIC_PERF_VOICE'),
      timeout: const Timeout(Duration(minutes: 5)));
}
