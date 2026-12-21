import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test('measure a complete snapshot into isolated Hive storage', () async {
    final port = int.parse(Platform.environment['MOMENTUM_E2E_PORT']!);
    final expected =
        int.parse(Platform.environment['MOMENTUM_BENCHMARK_TASKS']!);
    final token = Platform.environment['MOMENTUM_E2E_TOKEN']!;
    final directory = await Directory.systemTemp.createTemp('momentum-bench-');
    Hive.init(directory.path);
    // The benchmark is run explicitly against a disposable backend.
    // ignore: invalid_use_of_visible_for_testing_member
    final service = HiveService.forTesting(
      boxName: 'snapshot_benchmark',
      apiBaseUrl: 'http://127.0.0.1:$port',
      webSocketUrl: 'ws://127.0.0.1:$port/ws',
    );
    addTearDown(() async {
      await service.disconnectCloudSync();
      await Hive.close();
      await directory.delete(recursive: true);
    });
    await service.init();
    if (Platform.environment['MOMENTUM_BENCHMARK_WARM_LOCAL'] == '1') {
      final buckets = <String, List<Task>>{};
      for (var index = 0; index < expected; index++) {
        final date = DateTime.utc(2024, 1, 1).add(Duration(days: index % 256));
        final dateKey = date.toIso8601String().substring(0, 10);
        (buckets[dateKey] ??= []).add(Task(
          id: 'bench-${index.toString().padLeft(6, '0')}',
          task: 'Benchmark task $index',
          description: index % 1000 == 0
              ? 'Earlier notes'
              : 'Retained synthetic task notes for $index',
          dueDate: DateTime.parse(dateKey),
          steps: const [],
        ));
      }
      await Hive.box<List>('snapshot_benchmark').putAll(buckets);
    }
    final startRss = ProcessInfo.currentRss;
    var peakRss = startRss;
    final sample = Timer.periodic(const Duration(milliseconds: 10), (_) {
      final rss = ProcessInfo.currentRss;
      if (rss > peakRss) peakRss = rss;
    });
    final timer = Stopwatch()..start();
    try {
      await service.connectCloudSync(token);
    } finally {
      timer.stop();
      sample.cancel();
    }
    final endRss = ProcessInfo.currentRss;
    if (endRss > peakRss) peakRss = endRss;

    final seen = <int>{};
    for (final task
        in service.getAllTasksByDate().values.expand((rows) => rows)) {
      if (service.isDailyJournalTask(task)) continue;
      final index = int.parse(task.id.substring('bench-'.length));
      if (index < 0 ||
          index >= expected ||
          !seen.add(index) ||
          task.task != 'Benchmark task $index' ||
          task.description != 'Retained synthetic task notes for $index') {
        fail('The snapshot lost or changed a task.');
      }
    }
    expect(seen.length, expected);
    final known =
        Hive.box<List>('snapshot_benchmark').get('__meta_known_cloud_tasks__')!;
    expect(known.length, expected);
    expect(
        known.every(
            (row) => row[0] == row[1] && row[2] is String && row[3] is String),
        isTrue);
    debugPrint('snapshot_client_benchmark ${jsonEncode({
          'rows': expected,
          'elapsed_ms': timer.elapsedMilliseconds,
          'start_rss_bytes': startRss,
          'sampled_peak_rss_bytes': peakRss,
          'process_lifetime_peak_rss_bytes': ProcessInfo.maxRss,
        })}');
  }, timeout: const Timeout(Duration(minutes: 12)));
}
