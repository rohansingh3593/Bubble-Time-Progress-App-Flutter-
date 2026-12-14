import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/home_views.dart';
import 'package:momentum/services/api_client.dart';
import 'package:momentum/services/hive_service.dart';

final _day = DateTime(2026, 12, 10, 9);
const _token = 'local-fixture-token';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late Directory directory;
  late _ControlledCloud cloud;
  late HiveService first;
  late HiveService second;

  Future<void> initialize() async {
    directory = await Directory.systemTemp.createTemp('momentum_sync_');
    Hive.init(directory.path);
    cloud = await _ControlledCloud.start();
    first = cloud.client('client_a');
    second = cloud.client('client_b');
    await first.init();
    await second.init();
  }

  Future<void> cleanUp() async {
    await first.disconnectCloudSync();
    await second.disconnectCloudSync();
    await cloud.close();
    await Hive.close();
    await directory.delete(recursive: true);
  }

  test('two clients replay date moves and partial completion notifications',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    await second.connectCloudSync(_token);
    final step = TaskStep(id: 'step', name: 'Keep details', minutes: 7);
    final task = Task(
      id: 'shared-entity',
      task: 'Original task',
      description: 'Notes',
      category: 'Work',
      dueDate: _day,
      steps: [step],
    );
    await first.addTask(_day, task);
    await _until(() => _saved(second).length == 1);

    final next = _day.add(const Duration(days: 1));
    final last = _day.add(const Duration(days: 2));
    var source = _saved(first).single;
    for (final date in [next, last]) {
      await first.saveTaskChanges(source, source.copyWith(dueDate: date));
      await _until(() => _saved(second).any((item) => item.dueDate == date));
      cloud.notify('schedule_changed', {'task_id': task.id});
      await second.pullCloudTasks();
      expect(_saved(second).single.dueDate, date);
      source = _saved(first).single;
    }

    final caller = ApiClient(baseUrl: cloud.api, accessToken: _token);
    addTearDown(caller.close);
    await caller.completeTask(task.id);
    cloud.notify('task_completed', {'task_id': task.id, 'done': true});
    await _until(() => _saved(second).single.done);
    await second.disconnectCloudSync();
    await Hive.box<List>('client_b').close();
    await second.init();
    final result = _saved(second).single;
    expect(result.id, task.id);
    expect(result.task, task.task);
    expect(result.dueDate, last);
    expect(result.category, 'Work');
    expect(result.description, 'Notes');
    expect(result.done, isTrue);
    expect(result.steps!.single.toMap(), step.toMap());
    expect(second.getTasksForDate(_day).any((item) => item.id == task.id),
        isFalse);
    expect(second.getTasksForDate(next).any((item) => item.id == task.id),
        isFalse);
  });

  test('quarantined slug collisions sync as distinct tasks without overwriting',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final box = Hive.box<List>('client_a');
    await box.put('__meta_schema_version__', [2]);
    final titles = ['Read A+B', 'Read A-B', 'Read A-B', 'Élan', '你好', 'éLAN '];
    final tasks = titles.indexed.map((entry) {
      return Task(
        id: 'local-${entry.$1}',
        task: entry.$2,
        dueDate: _day,
        description: 'Notes ${entry.$1}',
      );
    }).toList();
    final valid = Task(
        id: 'valid',
        task: 'Named',
        dueDate: _day,
        legacyCloudId: 'valid-old-key');
    await box.put('2026-12-10', [...tasks, valid]);
    final sharedKey = ApiClient.legacyTaskCloudId(tasks.first);
    cloud.rows[sharedKey] = {
      ...ApiClient.taskToPayload(tasks.first),
      'task_id': sharedKey,
      'description': 'Ambiguous remote history',
    };
    await first.init();
    final identities = {
      for (final task in _saved(first)) task.id: ApiClient.taskCloudId(task),
    };
    expect(identities.values.toSet(), hasLength(7));
    expect(identities['valid'], 'valid-old-key');
    expect(identities.values, isNot(contains(sharedKey)));
    expect(first.legacyCloudConflictCount, greaterThanOrEqualTo(2));
    await box.put('__meta_schema_version__', [2]);
    await first.init();
    expect({
      for (final task in _saved(first)) task.id: ApiClient.taskCloudId(task),
    }, identities);

    await first.connectCloudSync(_token);
    for (final task in _saved(first)) {
      await first.saveTaskChanges(task, task.copyWith(important: true));
    }
    await first.pullCloudTasks();
    expect(cloud.rows, hasLength(8));
    expect(cloud.rows[sharedKey]!['description'], 'Ambiguous remote history');
    for (final task in tasks) {
      final remote = cloud.rows[identities[task.id]]!;
      expect(remote['entity_id'], task.id);
      expect(remote['description'], task.description);
    }
    await second.connectCloudSync(_token);
    expect(
        _saved(second).map((task) => task.id).toSet(), identities.keys.toSet());
    expect(second.legacyCloudConflictCount, 1);
    expect(cloud.rows[sharedKey]!['description'], 'Ambiguous remote history');
  });

  test(
      'a failed initial pull keeps data and retries without duplicate sessions',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.addTask(_day, Task(task: 'Local only', dueDate: _day));
    cloud.unavailable = true;
    final states = <CloudSyncState>[];
    first.cloudSyncState
        .addListener(() => states.add(first.cloudSyncState.value));
    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(cloud.getRequests, 3);
    expect(states, [
      CloudSyncState.connecting,
      CloudSyncState.synchronizing,
      CloudSyncState.failed
    ]);
    expect(Hive.box<List>('client_a').containsKey('__meta_cloud_account__'),
        isFalse);
    expect(_saved(first).single.task, 'Local only');
    cloud.unavailable = false;
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    await _until(() => cloud.sockets.length == 1);
    expect(cloud.maxSockets, 1);
  });

  test(
      'failed outgoing edits are kept through restart and replayed before pull',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(id: 'offline', task: 'Original', dueDate: _day);
    cloud.rows[task.id] = ApiClient.taskToPayload(task);
    await first.connectCloudSync(_token);
    cloud.unavailable = true;
    await first.saveTaskChanges(
        _saved(first).single, task.copyWith(description: 'Offline edit'));
    await first.pullCloudTasks();
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(_saved(first).single.description, 'Offline edit');
    await Hive.box<List>('client_a').close();
    await first.init();
    cloud.unavailable = false;
    await first.connectCloudSync(_token);
    expect(_saved(first).single.description, 'Offline edit');
    expect(cloud.rows[task.id]!['description'], 'Offline edit');
  });

  test('incomplete snapshots cannot create placeholders or change local data',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(id: 'existing', task: 'Keep local', dueDate: _day);
    await first.addTask(_day, task);
    cloud.rows[task.id] = {'task_id': task.id, 'done': true};
    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(_saved(first).single.task, 'Keep local');
    expect(_saved(first).single.done, isFalse);
  });

  test('an unacknowledged WebSocket times out and can be retried', () async {
    await initialize();
    addTearDown(cleanUp);
    await first.addTask(_day, Task(task: 'Available offline', dueDate: _day));
    cloud.withholdAuthentication = true;
    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(cloud.getRequests, 0);
    expect(_saved(first).single.task, 'Available offline');
    cloud.withholdAuthentication = false;
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    expect(cloud.maxSockets, 1);
  });

  testWidgets(
      'Settings displays a retry after an initial 503 and success on retry',
      (tester) async {
    await tester.runAsync(initialize);
    addTearDown(cleanUp);
    cloud.unavailable = true;
    await tester.pumpWidget(MaterialApp(home: SettingsView(service: first)));
    final connect = find.text('Cloud sync');
    await tester.scrollUntilVisible(connect, 350);
    await tester.pumpAndSettle();
    Future<void> enterToken(Finder tile) async {
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), _token);
      await tester.tap(find.text('Connect'));
      await tester.pump();
    }

    await tester.runAsync(() async {
      await enterToken(connect);
      await _until(() => first.cloudSyncState.value == CloudSyncState.failed);
    });
    await tester.pumpAndSettle();
    final retry = find.text('Retry cloud sync');
    expect(retry, findsOneWidget);
    expect(find.textContaining('could not finish'), findsOneWidget);
    expect(find.textContaining('connected and synchronized'), findsNothing);
    cloud.unavailable = false;
    await tester.runAsync(() async {
      await enterToken(retry);
      await _until(
          () => first.cloudSyncState.value == CloudSyncState.connected);
    });
    await tester.pumpAndSettle();
    expect(find.text('Connected and synchronized'), findsOneWidget);
    expect(retry, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}

List<Task> _saved(HiveService service) => service
    .getAllTasksByDate()
    .values
    .expand((tasks) => tasks)
    .where((task) => !service.isDailyJournalTask(task))
    .toList();

Future<void> _until(bool Function() ready) async {
  final clock = Stopwatch()..start();
  while (!ready() && clock.elapsed < const Duration(seconds: 6)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(ready(), isTrue);
}

class _ControlledCloud {
  _ControlledCloud(this.server);

  final HttpServer server;
  final sockets = <WebSocket>{};
  final rows = <String, Map<String, dynamic>>{};
  bool unavailable = false;
  bool withholdAuthentication = false;
  int getRequests = 0;
  int maxSockets = 0;

  String get api => 'http://127.0.0.1:${server.port}';

  static Future<_ControlledCloud> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _ControlledCloud(server);
    server.listen(fixture._handle);
    return fixture;
  }

  HiveService client(String name) => HiveService.forTesting(
      boxName: name,
      apiBaseUrl: api,
      webSocketUrl: 'ws://127.0.0.1:${server.port}/ws');

  void notify(String event, Map<String, dynamic> data) {
    for (final socket in sockets) {
      socket.add(jsonEncode({'event': event, 'data': data}));
    }
  }

  Future<void> _handle(HttpRequest request) async {
    if (request.uri.path == '/ws') {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((frame) {
        final data = jsonDecode(frame as String) as Map;
        if (data['event'] == 'authenticate' && data['token'] == _token) {
          sockets.add(socket);
          if (sockets.length > maxSockets) maxSockets = sockets.length;
          if (!withholdAuthentication) {
            socket.add(jsonEncode({'event': 'authenticated', 'data': {}}));
          }
        } else {
          unawaited(socket.close(1008));
        }
      }, onDone: () => sockets.remove(socket));
      return;
    }
    final response = request.response;
    response.headers.contentType = ContentType.json;
    Object data = <String, Object>{};
    if (request.headers.value('authorization') != 'Bearer $_token') {
      response.statusCode = 401;
    } else if (request.uri.path == '/sync/session') {
      data = {'user_id': 'fixture-owner'};
    } else if (unavailable) {
      if (request.method == 'GET') getRequests++;
      response.statusCode = 503;
      data = {'detail': 'Fixture outage'};
    } else if (request.method == 'GET') {
      getRequests++;
      data = rows.values.toList();
    } else {
      final body = (jsonDecode(await utf8.decoder.bind(request).join()) as Map)
          .cast<String, dynamic>();
      final id = request.method == 'POST'
          ? body['task_id'] as String
          : request.uri.pathSegments.last;
      final existing = rows[id];
      if (existing?['entity_id'] != null &&
          body['entity_id'] != null &&
          existing!['entity_id'] != body['entity_id']) {
        response.statusCode = 409;
      } else {
        rows[id] = {...?existing, ...body};
        // Older servers can send only changed fields. The client refreshes
        // canonical data through GET instead of decoding this patch as a Task.
        notify(request.method == 'PUT' ? 'task_completed' : 'task_updated',
            {'task_id': id, ...body});
        data = {'task': rows[id]!};
      }
    }
    response.write(jsonEncode(data));
    await response.close();
  }

  Future<void> close() async {
    for (final socket in sockets.toList()) {
      await socket.close();
    }
    await server.close(force: true);
  }
}
