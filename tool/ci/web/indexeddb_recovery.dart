import 'dart:convert';
import 'dart:js_interop';

import 'package:hive/hive.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/hive_indexed_db_web.dart';
import 'package:momentum/services/hive_migration_backup.dart';
import 'package:momentum/services/hive_persistence_value.dart';

@JS('location.hostname')
external JSString get _hostname;

@JS('fetch')
external JSPromise<JSAny?> _send(JSString url, JSAny? options);

Future<void> main() async {
  if (_hostname.toDart != '127.0.0.1') {
    throw StateError('The recovery fixture requires a loopback origin.');
  }
  final checks = <String>[];
  final result = <String, Object>{'checks': checks};
  try {
    await _verifyRecovery(checks);
  } catch (error, stack) {
    result['error'] = error.toString();
    result['stack'] = stack.toString();
  } finally {
    await Hive.close();
  }
  await _send(
    '/result'.toJS,
    {'method': 'POST', 'body': jsonEncode(result)}.jsify(),
  ).toDart;
}

Future<void> _verifyRecovery(List<String> checks) async {
  const name = 'momentum_indexeddb_ci';
  const schema = 4;
  const snapshotName = '${name}_before_schema_$schema';
  const settingsKey = '__fixture_settings__';
  const taskKey = '2024-02-29';
  const restoreName = '${name}_restored';
  const settings = [
    'fixture',
    {'flag': true, 'optional': null},
  ];
  final task = Task(
    id: 'recovery-task',
    legacyCloudId: 'legacy-fixture-key',
    recurringSeriesId: 'series-fixture',
    repeatTask: true,
    repeatFrequency: 'weekly',
    task: 'Synthetic task',
    description: 'Reviewed notes',
    dueDate: DateTime.utc(2024, 2, 29, 14, 45),
    estimatedMinutes: 42,
    steps: [
      TaskStep(id: 'parent', name: 'Prepare'),
      TaskStep(
        id: 'child',
        parentId: 'parent',
        name: 'Review',
        status: 'Completed',
        actualMinutes: 8,
        completedAt: DateTime.utc(2024, 2, 29, 14, 37),
      ),
    ],
    magicEstimate: const TaskEstimate(
      low: 15,
      likely: 22,
      high: 42,
      assumptions: 'Known scope',
      uncertainty: 'Review time',
      overridden: true,
    ),
  );
  final expected = {
    settingsKey: settings,
    taskKey: [task],
  };
  _require(!await indexedDbExists(name), 'Expected an empty test origin.');
  Hive.registerAdapter(TaskAdapter());
  Hive.registerAdapter(TaskStepAdapter());
  var source = await Hive.openBox<List>(name);
  _require(source.path == null, 'Expected a browser IndexedDB box.');
  await source.putAll(expected);

  await backupBeforeMigration(source, schema);
  await backupBeforeMigration(source, schema);
  final snapshot = await Hive.openBox<List>(snapshotName);
  final snapshotRecords = snapshot.toMap();
  final receipt = snapshotRecords.remove('__momentum_backup_verified__');
  _require(
    receipt is List && receipt.length == 2 && receipt.first == schema,
    'The backup verification receipt is missing.',
  );
  _requireRecords(expected, snapshotRecords);
  checks.add('verified_snapshot_reused');

  final restore = await Hive.openBox<List>(restoreName);
  await restore.putAll(snapshotRecords);
  await Hive.close();
  final reopened = await Hive.openBox<List>(restoreName);
  _requireRecords(expected, reopened.toMap());
  final restoredTask = reopened.get(taskKey)!.cast<Task>().single;
  _require(
    restoredTask.steps!.last.parentId == 'parent' &&
        restoredTask.steps!.last.actualMinutes == 8 &&
        restoredTask.magicEstimate?.likely == 22,
    'The restored task lost a nested relationship, duration, or estimate.',
  );
  checks.add('complete_restore_reopened');

  source = await Hive.openBox<List>(name);
  final damaged = await Hive.openBox<List>(snapshotName);
  await damaged.put(settingsKey, ['corrupted']);
  await damaged.close();
  await _requireMigrationFailure(
    () => backupBeforeMigration(source, schema),
    'backup could not be verified',
  );
  _requireRecords(expected, source.toMap());
  checks.add('corrupt_snapshot_rejected_source_preserved');

  await source.close();
  await Hive.deleteBoxFromDisk(name);
  await _requireMigrationFailure(
    () => guardBrowserDatabase(name, schema + 1),
    'active database is missing or empty',
  );
  _require(!await indexedDbExists(name), 'The active box was recreated.');
  _require(await indexedDbExists(snapshotName), 'The backup was deleted.');
  checks.add('missing_active_database_not_recreated');
}

Future<void> _requireMigrationFailure(
  Future<void> Function() action,
  String expectedMessage,
) async {
  try {
    await action();
  } on HiveMigrationException catch (error) {
    _require(error.message.contains(expectedMessage), error.message);
    return;
  }
  throw StateError('Expected a storage recovery error.');
}

void _require(bool condition, String message) {
  if (!condition) throw StateError(message);
}

void _requireRecords(Map<String, List> expected, Map<dynamic, List> actual) {
  _require(
      expected.length == actual.length &&
          expected.entries.every((entry) =>
              sameHivePersistenceValue(entry.value, actual[entry.key])),
      'Persisted records differ from the fixture.');
}
