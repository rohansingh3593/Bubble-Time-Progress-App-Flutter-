import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:hive/hive.dart';
import 'package:momentum/services/hive_service.dart';

import 'task_workload.dart';

@JS('location.hostname')
external JSString get _hostname;

@JS('navigator.userAgent')
external JSString get _userAgent;

@JS('fetch')
external JSPromise<JSAny?> _send(JSString url, JSAny? options);

Future<void> main() async {
  if (!(kReleaseMode || kProfileMode) || _hostname.toDart != '127.0.0.1') {
    throw StateError(
        'The fixture requires a profile or release localhost run.');
  }
  WidgetsFlutterBinding.ensureInitialized();
  const snapshotOnly = bool.fromEnvironment('MOMENTUM_PERF_SNAPSHOT_ONLY');
  const mutationsOnly = bool.fromEnvironment('MOMENTUM_PERF_MUTATIONS_ONLY');
  if (snapshotOnly && mutationsOnly) {
    throw ArgumentError('Choose one focused storage workload.');
  }
  final results = <Map<String, Object>>[];
  try {
    for (final count in volumes) {
      // This standalone benchmark uses the same isolated storage as tests.
      // ignore: invalid_use_of_visible_for_testing_member
      final storage = HiveService.forTesting(
        boxName: 'momentum_phase08_fixture_$count',
        apiBaseUrl: '',
        webSocketUrl: '',
        cloudSyncAvailable: false,
      );
      final workload = TaskWorkload(count, null, storage: storage);
      try {
        await workload.seed();
        if (snapshotOnly) {
          for (var i = -storageWarmups; i < trials; i++) {
            await workload.measure(
              'snapshot_readiness',
              () => storage.refreshProductivitySnapshotsFromTasks(
                onlyMissing: true,
              ),
              include: i >= 0,
            );
          }
        } else if (mutationsOnly) {
          await workload.runTaskMutations();
        } else {
          await workload.runStorage();
        }
        results.add({'count': count, 'samples_us': workload.samples});
      } finally {
        await Hive.close();
      }
    }
    await _post({
      'environment': 'isolated Chromium synthetic IndexedDB workload',
      'browser': _userAgent.toDart,
      'build_mode': kReleaseMode ? 'release' : 'profile',
      'commit': const String.fromEnvironment('MOMENTUM_PERF_COMMIT'),
      'flutter': const String.fromEnvironment('MOMENTUM_PERF_FLUTTER_VERSION'),
      'dart': const String.fromEnvironment('MOMENTUM_PERF_DART_VERSION'),
      'network': 'loopback only',
      if (snapshotOnly) 'workload': 'current snapshot readiness',
      if (mutationsOnly)
        'workload': 'task creation, editing, movement and deletion',
      'warmups': storageWarmups,
      'samples_per_metric': trials,
      'volumes': results,
    });
  } catch (error, stack) {
    await _post({'error': error.toString(), 'stack': stack.toString()});
  }
}

Future<void> _post(Map<String, Object> result) async {
  await _send(
    '/__momentum_fixture_result'.toJS,
    {'method': 'POST', 'body': jsonEncode(result)}.jsify(),
  ).toDart;
}
