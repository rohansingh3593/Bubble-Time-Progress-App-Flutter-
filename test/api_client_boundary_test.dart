import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/api_client.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/sync_endpoint.dart';

const _baseUrl = 'https://sync.example.test';
const _token = 'fixture-token';

void main() {
  ApiClient client(http.Response Function(http.Request) respond) {
    final result = ApiClient(
      baseUrl: _baseUrl,
      accessToken: _token,
      httpClient: MockClient((request) async => respond(request)),
    );
    addTearDown(result.close);
    return result;
  }

  test('server error messages do not include response data or bearer tokens',
      () async {
    const privateText = 'fixture private server response';
    final api = client((request) => http.Response(privateText, 503));
    await expectLater(
      api.fetchOwner(),
      throwsA(isA<ApiException>()
          .having((error) => error.statusCode, 'statusCode', 503)
          .having(
              (error) => error.toString(),
              'public message',
              allOf(contains('503'), isNot(contains(privateText)),
                  isNot(contains(_token))))),
    );
  });

  test('JSON parse failures redact the original response and source', () async {
    const privateText = 'fixture private JSON response';
    final api = client((request) => http.Response('{"$privateText"', 200));
    await expectLater(
      api.fetchOwner(),
      throwsA(isA<FormatException>()
          .having((error) => error.source, 'source', isNull)
          .having((error) => error.toString(), 'public message',
              isNot(contains(privateText)))),
    );
  });

  for (final owner in [null, '', '  ', 123]) {
    test('sync session rejects invalid owner ${jsonEncode(owner)}', () async {
      final api = client((request) => http.Response(
            jsonEncode({'user_id': owner}),
            200,
          ));
      await expectLater(api.fetchOwner(), throwsFormatException);
    });
  }

  test('session expiry is optional and must include a timezone', () async {
    final expiry = DateTime.utc(2031, 9);
    final api = client((request) => http.Response(
          jsonEncode({
            'user_id': 'owner',
            'expires_at': expiry.toIso8601String(),
          }),
          200,
        ));
    expect((await api.fetchSyncSession()).expiresAt, expiry);

    final invalid = client((request) => http.Response(
          jsonEncode({
            'user_id': 'owner',
            'expires_at': '2031-09-01T00:00:00',
          }),
          200,
        ));
    await expectLater(invalid.fetchSyncSession(), throwsFormatException);
  });

  test('authenticated sync requests reject redirects', () async {
    final api = client((request) {
      expect(request.followRedirects, isFalse);
      return http.Response('', 307,
          headers: {'location': 'https://untrusted.example.test'});
    });
    await expectLater(
      api.fetchSyncSession(),
      throwsA(isA<ApiException>()
          .having((error) => error.statusCode, 'statusCode', 307)),
    );
  });

  test('legacy task writes use the same redirect and error policy', () async {
    final api = client((request) {
      expect(request.followRedirects, isFalse);
      return http.Response('', 307,
          headers: {'location': 'https://untrusted.example.test'});
    });
    await expectLater(
        api.completeTask('fixture'), throwsA(isA<ApiException>()));
    await expectLater(
        api.updateTaskTime(
            taskId: 'fixture',
            title: 'Task',
            startTime: '09:00',
            endTime: '10:00'),
        throwsA(isA<ApiException>()));
  });

  test('secure endpoint policy rejects cleartext and credentials in URLs', () {
    expect(validSyncEndpoint('https://sync.example.test/api', secureOnly: true),
        isTrue);
    expect(
        validSyncEndpoint('wss://sync.example.test/ws',
            websocket: true, secureOnly: true),
        isTrue);
    expect(
        validSyncEndpoint('http://127.0.0.1:8000', secureOnly: true), isFalse);
    expect(
        validSyncEndpoint('ws://127.0.0.1:8000/ws',
            websocket: true, secureOnly: true),
        isFalse);
    for (final url in [
      'https://secret@sync.example.test',
      'https://sync.example.test?token=secret',
      'https://sync.example.test#secret',
      'https:// sync.example.test',
    ]) {
      expect(
          () => ApiClient(baseUrl: url, accessToken: _token),
          throwsA(isA<FormatException>()
              .having((error) => error.source, 'redacted URL', isNull)));
    }
  });

  for (final response in <(String, Object, bool)>[
    ('legacy array', <Object>[], false),
    (
      'complete owner response',
      {'user_id': 'owner', 'complete': true, 'tasks': []},
      true
    ),
    (
      'cursor present',
      {
        'user_id': 'owner',
        'complete': true,
        'tasks': [],
        'next_cursor': 'page-2'
      },
      false
    ),
    (
      'has_more present',
      {'user_id': 'owner', 'complete': true, 'tasks': [], 'has_more': true},
      false
    ),
  ]) {
    test('snapshot authority distinguishes ${response.$1}', () async {
      final api = client((request) {
        expect(request.method, 'GET');
        expect(request.url, Uri.parse('$_baseUrl/tasks?snapshot=true'));
        return http.Response(jsonEncode(response.$2), 200);
      });
      final snapshot = await api.fetchTaskSnapshot('owner');
      expect(snapshot.records, isEmpty);
      expect(snapshot.authoritative, response.$3);
    });
  }

  test('conditional updates encode legacy keys and require matching identity',
      () async {
    const cloudKey = 'legacy/June ? #';
    const revision = '2024-02-29T20:00:00+05:30';
    final task = Task(
      id: 'client-id',
      legacyCloudId: cloudKey,
      task: 'Update',
      dueDate: DateTime(2024, 2, 29),
    );
    final api = client((request) {
      expect(request.method, 'PUT');
      expect(request.url.scheme, 'https');
      expect(request.url.host, 'sync.example.test');
      expect(request.url.pathSegments, ['tasks', cloudKey]);
      expect(request.url.queryParameters, {'expected_updated_at': revision});
      expect(request.headers['authorization'], 'Bearer $_token');
      expect(
        jsonDecode(request.body),
        {'description': 'local edit', 'entity_id': task.id},
      );
      return http.Response(
          jsonEncode({
            'task': {'task_id': cloudKey, 'entity_id': 'unexpected-entity'},
          }),
          200);
    });
    await expectLater(
      api.updateTask(
        task,
        {'description': 'local edit'},
        expectedUpdatedAt: revision,
      ),
      throwsA(isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('write acknowledgement'),
      )),
    );
  });

  test(
      'deletion accepts no-content and rejects a different task acknowledgement',
      () async {
    final task =
        Task(id: 'local', task: 'Delete', dueDate: DateTime(2024, 2, 29));
    var status = 204;
    final api = client((request) {
      expect(request.method, 'DELETE');
      expect(request.url.pathSegments, ['tasks', task.id]);
      expect(request.url.queryParameters, {'entity_id': task.id});
      return status == 204
          ? http.Response('', status)
          : http.Response('{"task_id":"other"}', status);
    });
    await api.deleteTask(task);
    status = 200;
    await expectLater(api.deleteTask(task), throwsFormatException);
  });

  test('legacy integral values and date-only schedules are parsed exactly', () {
    final task = ApiClient.taskFromPayload({
      ..._validTask,
      'title': '  Review  ',
      'estimated_minutes': '25',
      'hour_slot': 23.0,
      'start_time': '23:50',
      'end_time': '00:15',
    });
    expect(task.dueDate, DateTime(2024, 2, 29, 23, 50));
    expect(task.task, 'Review');
    expect(task.estimatedMinutes, 25);
    expect(task.hourSlot, 23);
    expect(ApiClient.taskToPayload(task)['end_time'], '00:15');
  });

  for (final invalid in <(String, Map<String, Object?>)>[
    ('missing entity ID', {'entity_id': '  '}),
    ('non-canonical date', {'due_date': '2023-02-29'}),
    ('year zero', {'due_date': '0000-01-01'}),
    ('invalid hour', {'start_time': '24:00'}),
    ('invalid minute', {'end_time': '00:60'}),
    ('fractional duration', {'estimated_minutes': 1.25}),
    ('non-numeric duration', {'estimated_minutes': 'ten'}),
    ('negative duration', {'estimated_minutes': -1}),
    (
      'non-object step',
      {
        'steps': [42]
      }
    ),
    (
      'missing step name',
      {
        'steps': [
          {'id': 'step'}
        ]
      }
    ),
    (
      'invalid step duration',
      {
        'steps': [
          {'id': 'step', 'name': 'Step', 'minutes': -1}
        ]
      }
    ),
  ]) {
    test('remote task decoder rejects ${invalid.$1}', () {
      expect(
        () => ApiClient.taskFromPayload({..._validTask, ...invalid.$2}),
        throwsFormatException,
      );
    });
  }

  for (final endpoint in [
    (
      name: 'API URL user-info',
      api: 'https://user@sync.example.test',
      ws: 'wss://sync.example.test/ws',
    ),
    (
      name: 'API URL query',
      api: 'https://sync.example.test?token=url-secret',
      ws: 'wss://sync.example.test/ws',
    ),
    (
      name: 'WebSocket URL fragment',
      api: _baseUrl,
      ws: 'wss://sync.example.test/ws#fragment',
    ),
    (
      name: 'WebSocket URL HTTP scheme',
      api: _baseUrl,
      ws: 'https://sync.example.test/ws',
    ),
  ]) {
    test('sync rejects ${endpoint.name} during configuration validation',
        () async {
      final service = HiveService.forTesting(
        boxName: 'unused',
        apiBaseUrl: endpoint.api,
        webSocketUrl: endpoint.ws,
      );
      await expectLater(
        service.connectCloudSync(_token),
        throwsA(isA<CloudSyncException>().having(
          (error) => error.message,
          'message',
          allOf(
              contains('endpoints are invalid'), isNot(contains('url-secret'))),
        )),
      );
      expect(service.cloudSyncState.value, CloudSyncState.disconnected);
    });
  }
}

const _validTask = <String, Object?>{
  'task_id': 'remote',
  'title': 'Remote task',
  'due_date': '2024-02-29',
};
