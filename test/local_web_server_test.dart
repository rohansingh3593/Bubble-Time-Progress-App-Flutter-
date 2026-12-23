import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/local_web_server.dart';

class _PlannerAssets extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(await File(key).readAsBytes());
}

// Override only the test binding's mock client for this loopback fixture.
class _RealHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('network selection requires a private IPv4 address and matching subnet',
      () {
    final home = LocalWebNetwork('wifi', '192.168.1.130', 25);
    expect(home.port, 0);
    final emulator = LocalWebNetwork.loopback(port: 8765);
    expect(emulator.contains(InternetAddress.loopbackIPv4), isTrue);
    expect(emulator.contains(InternetAddress('10.0.2.16')), isFalse);
    expect(emulator.contains(InternetAddress('192.168.1.130')), isFalse);
    expect(LocalWebNetwork('wlan0', '10.0.2.16', 24).ip.isLoopback, isFalse);
    expect(home.contains(InternetAddress('192.168.1.129')), isTrue);
    expect(home.contains(InternetAddress('192.168.1.127')), isFalse);
    expect(home.contains(InternetAddress.loopbackIPv4), isFalse);
    expect(home.contains(InternetAddress.loopbackIPv6), isFalse);
    expect(home.matches(LocalWebNetwork('wifi', '192.168.1.130', 24)), isFalse);
    expect(
        LocalWebNetwork('wifi', '172.16.1.1', 12)
            .contains(InternetAddress('172.31.0.5')),
        isTrue);
    expect(
        LocalWebNetwork('wifi', '10.1.0.1', 8)
            .contains(InternetAddress('10.2.0.1')),
        isTrue);
    for (final address in [
      '0.0.0.0',
      '127.0.0.1',
      '172.15.1.2',
      '172.32.1.2',
      '192.0.2.7',
      '::1',
    ]) {
      expect(() => LocalWebNetwork('wifi', address, 24), throwsFormatException);
    }
    for (final prefix in [7, 31]) {
      expect(() => LocalWebNetwork('wifi', '10.1.2.3', prefix),
          throwsFormatException);
    }
  });

  group('Local Web HTTP', () {
    const day = '2024-12-31';
    const draft = {
      'date': day,
      'title': 'Plan review ✓',
      'category': 'Work',
      'priority': 'High',
      'minute': 540,
    };
    late Directory directory;
    late HiveService store;
    late LocalWebServer server;
    late HttpClient client;
    late Completer<String> closed;
    late int changes;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('local_web_server_');
      Hive.init(directory.path);
      store = HiveService.forTesting(
        boxName: 'http_planner',
        cloudSyncAvailable: false,
        apiBaseUrl: 'https://example.invalid',
        webSocketUrl: 'wss://example.invalid/ws',
      );
      await store.init();
      client =
          HttpOverrides.runWithHttpOverrides(() => HttpClient(), _RealHttp())
            ..connectionTimeout = const Duration(seconds: 3)
            ..findProxy = (_) => 'DIRECT';
      changes = 0;
    });

    tearDown(() async {
      client.close(force: true);
      await Hive.close();
      await directory.delete(recursive: true);
    });

    Future<void> start({Duration timeout = const Duration(minutes: 5)}) async {
      closed = Completer<String>();
      server = await LocalWebServer.start(
        network: LocalWebNetwork.loopback(),
        store: store,
        bundle: _PlannerAssets(),
        changed: () => changes++,
        closed: closed.complete,
        pairingTimeout: timeout,
      );
      addTearDown(server.stop);
    }

    Future<({String text, HttpHeaders headers})> request(
      String path, {
      int status = 200,
      String? token,
      Object? body,
      String? origin,
      String? host,
      bool head = false,
      bool omitOrigin = false,
      ContentType? contentType,
    }) async {
      final method = head
          ? 'HEAD'
          : body == null
              ? 'GET'
              : 'POST';
      final req = await client.openUrl(method, Uri.parse('${server.url}$path'));
      if (host != null) req.headers.set('Host', host);
      if (!omitOrigin && (origin != null || body != null)) {
        req.headers.set('Origin', origin ?? server.url);
      }
      if (token != null) req.headers.set('Authorization', 'Bearer $token');
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        req.headers.contentType = contentType ?? ContentType.json;
        req.contentLength = bytes.length;
        req.add(bytes);
      }
      final response = await req.close();
      final text = await utf8.decoder.bind(response).join();
      expect(response.statusCode, status, reason: '$method $path');
      expect(response.headers.value('cache-control'), 'no-store');
      expect(response.headers.value('access-control-allow-origin'), isNull);
      if (head) expect(text, isEmpty);
      if (!head || status != 200) {
        expect(response.headers.value('X-Momentum-Open'), isNull);
      }
      if (head && status != 200) {
        expect(response.headers.value('X-Momentum-Local-Web'), isNull);
      }
      return (text: text, headers: response.headers);
    }

    Future<String> pair() async {
      final code = server.code;
      expect(code, matches(RegExp(r'^\d{8}$')));
      final result = await request('/api/pair', body: {'code': code});
      final token = jsonDecode(result.text)['token'] as String;
      expect(token, isNotEmpty);
      expect(server.peer, InternetAddress.loopbackIPv4.address);
      expect(server.code, isEmpty);
      expect(changes, 1);
      return token;
    }

    test('loopback HEAD identifies each start only while awaiting pairing',
        () async {
      await start();
      final code = server.code;
      final first = await request('/', head: true);
      expect(first.headers.value('X-Momentum-Local-Web'), '1');
      final openId = first.headers.value('X-Momentum-Open');
      expect(openId, matches(RegExp(r'^[a-f0-9]{32}$')));
      final again = await request('/', head: true);
      expect(again.headers.value('X-Momentum-Open'), openId);
      expect(server.code, code);
      expect(changes, 0);
      await pair();
      final paired = await request('/', head: true);
      expect(paired.headers.value('X-Momentum-Local-Web'), '1');
      expect(paired.headers.value('X-Momentum-Open'), isNull);
      await server.stop();
      await start();
      final restarted = await request('/', head: true);
      final nextId = restarted.headers.value('X-Momentum-Open');
      expect(nextId, matches(RegExp(r'^[a-f0-9]{32}$')));
      expect(nextId, isNot(openId));
    });

    test('loopback readiness requires the root path and valid host and origin',
        () async {
      await start();
      await request('/', head: true, host: 'example.invalid', status: 403);
      await request('/',
          head: true, origin: 'https://example.invalid', status: 403);
      await request('/api/week', head: true, status: 401);
      await request('/index.html', head: true, status: 401);
      expect(server.peer, isNull);
      expect(changes, 0);
    });

    test(
        'serves only bundled assets and requires one-time pairing and authorization',
        () async {
      await start();
      for (final file in ['index.html', 'style.css', 'app.js']) {
        final page = await request(file == 'index.html' ? '/' : '/$file');
        expect(page.text, await File('assets/local_web/$file').readAsString());
        expect(page.headers.value('content-security-policy'),
            contains("frame-ancestors 'none'"));
        expect(page.headers.value('x-content-type-options'), 'nosniff');
        if (file == 'index.html') {
          expect(page.headers.value('X-Momentum-Local-Web'), '1');
        }
      }
      await request('/unknown', status: 404);
      await request('/api/week', status: 401);
      final code = server.code;
      await request('/api/pair',
          body: {'code': code}, omitOrigin: true, status: 403);
      await request('/api/pair',
          body: {'code': code}, origin: 'https://example.invalid', status: 403);
      expect(server.code, code);
      final token = await pair();
      await request('/api/pair', body: {'code': code}, status: 403);
      await request('/api/week', token: 'invalid', status: 401);
      await request('/api/week',
          token: token, origin: 'https://example.invalid', status: 403);
      await request('/api/week',
          token: token, host: 'example.invalid', status: 403);
      await request('/api/tasks',
          body: draft, token: token, omitOrigin: true, status: 403);
      await request('/api/tasks', body: draft, status: 401);
      await request('/api/tasks', token: token, status: 405);
      await request('/api/week', token: token);
      expect(store.getAllTasksByDate(includeJournal: false), isEmpty);
    });

    test('paired browser and phone share one week and one completion record',
        () async {
      await start();
      final token = await pair();
      await request('/api/tasks', token: token, body: draft);
      final date = DateTime.parse(day);
      final task = store.getMasterTaskOccurrencesForDate(date).single;
      expect(task.task, draft['title']);
      expect(task.hourSlot, 9);
      Future<Map<String, dynamic>> readTask() async {
        final response = await request('/api/week?date=$day', token: token);
        final week = jsonDecode(response.text);
        expect(week['selected'], day);
        expect(week['days'], hasLength(7));
        expect(week['days'][1]['date'], day);
        return week['days'][1]['tasks'].single as Map<String, dynamic>;
      }

      final row = await readTask();
      expect(row['id'], task.id);
      expect(row['minute'], draft['minute']);
      expect(row['done'], isFalse);
      await request('/api/complete', token: token, body: {
        'date': day,
        'id': task.id,
        'done': true,
      });
      expect(store.findStoredTask(task.id)?.done, isTrue);
      expect((await readTask())['done'], isTrue);
      await store.setTaskOccurrenceCompleted(task, date, false);
      expect((await readTask())['done'], isFalse);
      await request('/api/disconnect', body: {}, token: token);
      expect(await closed.future.timeout(const Duration(seconds: 3)),
          contains('disconnected'));
      expect(server.peer, isNull);
      expect(server.code, isEmpty);
      expect(store.findStoredTask(task.id), isNotNull);
    });

    test('rejects malformed requests before saving a task', () async {
      await start();
      final token = await pair();
      await request('/api/tasks',
          token: token,
          body: draft,
          contentType: ContentType.text,
          status: 415);
      await request('/api/tasks',
          token: token, body: {'title': 'a' * 4096}, status: 413);
      for (final body in [
        [draft],
        {...draft, 'title': 'one\ntwo'},
        {...draft, 'date': '2024-02-30'},
        {...draft, 'minute': 541},
        {...draft, 'category': 'Journal'},
      ]) {
        await request('/api/tasks', token: token, body: body, status: 400);
      }
      await request('/api/week?date=2024-13-01', token: token, status: 400);
      await request('/api/complete',
          token: token,
          body: {
            'id': 'missing',
            'date': day,
            'done': true,
          },
          status: 409);
      expect(store.getAllTasksByDate(includeJournal: false), isEmpty);
    });

    test('five rejected pairings stop the listener', () async {
      await start();
      for (var i = 1; i <= 5; i++) {
        await request('/api/pair',
            body: {'code': 'invalid'}, status: i == 5 ? 429 : 401);
      }
      expect(await closed.future.timeout(const Duration(seconds: 3)),
          contains('Too many'));
      expect(server.code, isEmpty);
      expect(changes, 0);
    });

    test('an unused code expires and clears the listener', () async {
      await start(timeout: const Duration(milliseconds: 30));
      expect(await closed.future.timeout(const Duration(seconds: 3)),
          contains('expired'));
      expect(server.code, isEmpty);
      expect(server.peer, isNull);
      expect(changes, 0);
    });

    test(
        'a cloud link blocks both existing and new sessions without losing data',
        () async {
      await start();
      final token = await pair();
      final box = Hive.box<List>(store.boxName);
      const account = ['https://example.invalid', 'saved-owner'];
      await box.put('__meta_cloud_account__', account);
      await request('/', head: true, status: 403);
      await request('/api/week', token: token, status: 403);
      await request('/api/tasks', body: draft, token: token, status: 403);
      await server.stop();
      await expectLater(start(), throwsStateError);
      expect(box.get('__meta_cloud_account__'), account);
      expect(store.getAllTasksByDate(includeJournal: false), isEmpty);
    });
  });
}
