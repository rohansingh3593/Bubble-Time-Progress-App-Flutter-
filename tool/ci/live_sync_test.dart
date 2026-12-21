import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/api_client.dart';
import 'package:momentum/services/hive_service.dart';

const _id = 'phase10-live-task';
const _owner = 'phase10-owner';
const _dateKey = '2024-02-29';
final _date = DateTime(2024, 2, 29);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test('offline conflict survives reopening and resolves on two live clients',
      () async {
    final port = int.parse(Platform.environment['MOMENTUM_E2E_PORT']!);
    final token = Platform.environment['MOMENTUM_E2E_TOKEN']!;
    final endpoint = 'http://127.0.0.1:$port';
    final directory = await Directory.systemTemp.createTemp('momentum-live-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    Future<HiveService> open(String name) async {
      // This opt-in test is run explicitly outside the default test directory.
      // ignore: invalid_use_of_visible_for_testing_member
      final store = HiveService.forTesting(
        boxName: name,
        apiBaseUrl: endpoint,
        webSocketUrl: 'ws://127.0.0.1:$port/ws',
      );
      await store.init();
      return store;
    }

    final api = ApiClient(baseUrl: endpoint, accessToken: token);
    addTearDown(api.close);
    var first = await open('client_a');
    addTearDown(() => first.disconnectCloudSync());
    var second = await open('client_b');
    addTearDown(() => second.disconnectCloudSync());

    await first.connectCloudSync(token);
    await second.connectCloudSync(token);
    for (final client in [first, second]) {
      expect(client.cloudSyncState.value, CloudSyncState.connected);
      expect(client.findStoredTask(_id), isNull);
    }
    final createdOnSecond = _observe(second, (task) => task.task == 'Original');
    await Future.wait([
      createdOnSecond,
      first.addTask(
        _date,
        Task(
          id: _id,
          task: 'Original',
          description: 'Original notes',
          dueDate: _date,
          estimatedMinutes: 25,
          steps: [
            TaskStep(id: 'parent', name: 'Prepare'),
            TaskStep(id: 'child', parentId: 'parent', name: 'Review'),
          ],
        ),
      ),
    ]);
    final original = await _serverTask(api);
    expect(original['title'], 'Original');
    expect(original['description'], 'Original notes');

    await first.disconnectCloudSync();
    final offline = first.findStoredTask(_id)!;
    await first.saveTaskChanges(offline,
        offline.copyWith(task: 'Offline edit', description: 'My notes'));
    await Hive.box<List>('client_a').close();
    first = await open('client_a');
    expect(first.findStoredTask(_id)!.task, 'Offline edit');
    expect(first.findStoredTask(_id)!.description, 'My notes');
    expect(await _serverTask(api), original);

    final online = second.findStoredTask(_id)!;
    await second.saveTaskChanges(online,
        online.copyWith(task: 'Online edit', description: 'Online notes'));
    await second.pullCloudTasks();
    final concurrent = await _serverTask(api);
    expect(concurrent['title'], 'Online edit');
    expect(concurrent['description'], 'Online notes');
    expect(concurrent['_id'], original['_id']);
    expect(concurrent['updated_at'], isNot(original['updated_at']));

    await first.connectCloudSync(token);
    expect(first.cloudSyncState.value, CloudSyncState.connectedWithIssues);
    final conflict = first.cloudTaskConflicts.single;
    expect(conflict.local.description, 'My notes');
    expect(conflict.remote!.description, 'Online notes');
    expect(conflict.fields.map((field) => field.label), ['Title', 'Notes']);
    expect(conflict.fields.every((field) => field.overlaps), isTrue);
    expect(await _serverTask(api), concurrent);

    final resolvedOnSecond = _observe(second,
        (task) => task.task == 'Online edit' && task.description == 'My notes');
    await Future.wait([
      resolvedOnSecond,
      first.resolveCloudConflict(conflict, CloudConflictDecision.merge,
          localFields: {'Notes'}),
    ]);
    final resolved = await _serverTask(api);
    expect(resolved['_id'], original['_id']);
    expect(resolved['updated_at'], isNot(concurrent['updated_at']));
    expect(resolved['title'], 'Online edit');
    expect(resolved['description'], 'My notes');
    expect(first.cloudTaskConflicts, isEmpty);

    await Future.wait([first.pullCloudTasks(), second.pullCloudTasks()]);
    await first.disconnectCloudSync();
    await second.disconnectCloudSync();
    await Hive.close();
    first = await open('client_a');
    second = await open('client_b');
    for (final client in [first, second]) {
      final local = client.findStoredTask(_id)!;
      expect(ApiClient.taskToPayload(local),
          ApiClient.taskToPayload(ApiClient.taskFromPayload(resolved)));
      expect(local.dueDate, _date);
      expect(local.estimatedMinutes, 25);
      expect(local.steps!.last.parentId, 'parent');
      expect(client.cloudTaskConflicts, isEmpty);
    }
  }, timeout: const Timeout(Duration(seconds: 60)));
}

// The observing client does not explicitly pull either observed update.
Future<void> _observe(HiveService storage, bool Function(Task) matches) async {
  await Hive.box<List>(storage.boxName).watch(key: _dateKey).firstWhere((_) {
    final task = storage.findStoredTask(_id);
    return task != null && matches(task);
  }).timeout(const Duration(seconds: 12));
}

Future<Map<String, dynamic>> _serverTask(ApiClient api) async {
  final snapshot = await api.fetchTaskSnapshot(_owner);
  expect(snapshot.authoritative, isTrue);
  final task = snapshot.records.single as Map<String, dynamic>;
  expect(task['task_id'], _id);
  expect(task['entity_id'], _id);
  expect(task['user_id'], _owner);
  return task;
}
