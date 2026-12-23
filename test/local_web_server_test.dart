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
      'minute': 541,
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
      final content = response.headers.contentType?.primaryType;
      String text = '';
      if (content == 'image' || content == 'font') {
        await response.drain<void>();
      } else {
        text = await utf8.decoder.bind(response).join();
      }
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

    Future<Map<String, dynamic>> week(String token,
        {String date = day, String? version}) async {
      final uri = Uri(path: '/api/week', queryParameters: {
        'date': date,
        if (version != null) 'version': version,
      });
      final response = await request(uri.toString(), token: token);
      return jsonDecode(response.text) as Map<String, dynamic>;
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
      for (final file in [
        'index.html',
        'style.css',
        'app.js',
        'dashboard.js',
        'icons.js',
        'FONT-LICENSES.txt'
      ]) {
        final page = await request(file == 'index.html' ? '/' : '/$file');
        expect(page.text, await File('assets/local_web/$file').readAsString());
        expect(page.headers.value('content-security-policy'),
            contains("frame-ancestors 'none'"));
        expect(page.headers.value('x-content-type-options'), 'nosniff');
        if (file == 'index.html') {
          expect(page.headers.value('X-Momentum-Local-Web'), '1');
        }
      }
      for (final file in [
        'morning.webp',
        'dm.woff2',
        'dm-bold.woff2',
        'lora.woff2'
      ]) {
        final asset = await request('/$file');
        expect(asset.headers.contentType?.mimeType,
            file.endsWith('.webp') ? 'image/webp' : 'font/woff2');
        expect(asset.headers.contentLength,
            await File('assets/local_web/$file').length());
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

    test('new write routes require pairing, bearer token and same origin',
        () async {
      await start();
      const routes = ['/api/tasks/edit', '/api/wellness', '/api/timer'];
      for (final route in routes) {
        await request(route, body: {}, status: 401);
      }
      final token = await pair();
      for (final route in routes) {
        await request(route, body: {}, token: 'expired', status: 401);
        await request(route,
            body: {},
            token: token,
            origin: 'https://example.invalid',
            status: 403);
      }
    });

    test('idle polls return only the timer until a phone edit or day change',
        () async {
      await start();
      final token = await pair();
      var full = await week(token);
      expect(full['hour'], inInclusiveRange(0, 23));
      expect(full['categories'], contains('Work'));
      expect(full['summary']['xp'], 0);
      expect(full['version'], isNotEmpty);
      // A minute rollover between requests may legitimately refresh the week.
      var idle = await week(token, version: full['version']);
      if (idle['version'] != null) {
        expect(idle['version'], isNot(full['version']));
        full = idle;
        idle = await week(token, version: full['version']);
      }
      expect(idle, {'unchanged': true, 'timer': full['summary']['timer']});
      final selected =
          await week(token, date: '2025-01-01', version: full['version']);
      expect(selected['selected'], '2025-01-01');
      expect(selected['version'], isNot(full['version']));
      await store.setUsername('Rohan Example');
      final changed = await week(token, version: full['version']);
      expect(changed['version'], isNot(full['version']));
      expect(changed['summary']['firstName'], 'Rohan');
      expect(jsonEncode(changed), isNot(contains('Example')));
    });

    test('minute-precision edit moves one record and rejects stale writes',
        () async {
      await start();
      final token = await pair();
      await request('/api/tasks', token: token, body: draft);
      final before = await week(token);
      final task = before['days'][1]['tasks'].single;
      expect(task['minute'], 541);
      final edit = {
        ...draft,
        'from': day,
        'id': task['id'],
        'revision': task['revision'],
        'title': 'Rescheduled',
        'minute': 1439,
        'date': '2025-01-01',
      };
      await request('/api/tasks/edit', token: token, body: edit);
      final after = await week(token, version: before['version']);
      expect(after['days'][1]['tasks'], isEmpty);
      final moved = after['days'][2]['tasks'].single;
      expect(moved['id'], task['id']);
      expect(moved['minute'], 1439);
      expect(moved['revision'], isNot(task['revision']));
      final saved = store.findStoredTask(task['id'])!;
      expect(saved.task, 'Rescheduled');
      expect(saved.dueDate, DateTime(2025, 1, 1, 23, 59));

      await store.setTaskOccurrenceCompleted(saved, DateTime(2025, 1, 1), true);
      await request('/api/tasks/edit', token: token, status: 409, body: {
        ...edit,
        'from': edit['date'],
        'revision': moved['revision'],
        'title': 'Outdated',
      });
      await request('/api/complete', token: token, status: 409, body: {
        'date': edit['date'],
        'id': moved['id'],
        'revision': moved['revision'],
        'done': false,
      });
      final fresh = (await week(token))['days'][2]['tasks'].single;
      expect(fresh['done'], isTrue);
      expect(fresh['title'], 'Rescheduled');
      await request('/api/complete', token: token, body: {
        'date': edit['date'],
        'id': fresh['id'],
        'revision': fresh['revision'],
        'done': false,
      });
      expect(store.findStoredTask(task['id'])!.done, isFalse);
    });

    test('dashboard creates a daily habit shared across dates', () async {
      await start();
      final token = await pair();
      await request('/api/tasks', token: token, body: {
        ...draft,
        'routine': true,
        'minute': null,
      });
      final days = (await week(token))['days'];
      final habit = days[1]['tasks'].single;
      expect(habit['routine'], isTrue);
      expect(habit['frequency'], 'daily');
      expect(habit['minute'], isNull);
      expect(days[2]['tasks'].single['title'], draft['title']);
      await request('/api/complete', token: token, body: {
        'id': habit['id'],
        'date': day,
        'revision': habit['revision'],
        'done': true,
      });
      final updated = (await week(token))['days'];
      expect(updated[1]['tasks'].single['done'], isTrue);
      expect(updated[2]['tasks'].single['done'], isFalse);
    });

    test('phone and dashboard merge separate fields and reject stale notes',
        () async {
      await start();
      final token = await pair();
      final date = DateTime.parse(day);
      final before = await week(token);
      final longNote = '✍' * 1800;
      final note = {
        'date': day,
        'field': 'note',
        'expected': '',
        'value': longNote
      };
      await request('/api/wellness', token: token, body: note);
      expect(store.localWebWellness(date)['note'], longNote);
      await store.localWebUpdateWellness(
          date, 'note', 'From phone', longNote, () => true);
      await request('/api/wellness', token: token, status: 409, body: {
        ...note,
        'expected': longNote,
        'value': 'Unsaved draft',
      });
      for (final update in [
        ('water', 0, 6),
        ('mood', null, 2),
        ('energy', 0, 3)
      ]) {
        await request('/api/wellness', token: token, body: {
          'date': day,
          'field': update.$1,
          'expected': update.$2,
          'value': update.$3,
        });
      }
      final after = await week(token, version: before['version']);
      expect(after['days'][1]['wellness'],
          {'water': 6, 'mood': 2, 'energy': 3, 'note': 'From phone'});
      expect(after['days'][2]['wellness']['note'], isEmpty);
    });

    test(
        'paired timer controls follow phone changes and reject stale revisions',
        () async {
      await start();
      final token = await pair();
      await request('/api/timer', token: token, body: {
        'action': 'reset',
        'revision': 0,
        'seconds': 300,
      });
      await request('/api/timer',
          token: token, body: {'action': 'start', 'revision': 1});
      expect(store.dashboardFocus.duration, 300);
      expect(store.dashboardFocus.running, isTrue);
      final before = await week(token);
      await store.localWebTimer('pause', 2, null, () => true);
      await request('/api/timer',
          token: token,
          status: 409,
          body: {'action': 'reset', 'revision': 2, 'seconds': 3000});
      final after = await week(token, version: before['version']);
      expect(after['summary']['timer'], store.dashboardFocus.toJson());
      expect(after['summary']['timer']['running'], isFalse);
      expect(after['summary']['timer']['duration'], 300);
    });

    test('invalid edit, tracker and timer payloads leave data unchanged',
        () async {
      await start();
      final token = await pair();
      for (final body in [
        {...draft, 'id': 'a', 'from': day},
        {...draft, 'from': day, 'id': 'a', 'revision': ''},
        {...draft, 'id': 'a', 'revision': 'a'},
      ]) {
        await request('/api/tasks/edit', token: token, status: 400, body: body);
      }
      await request('/api/complete', token: token, status: 400, body: {
        'id': 'a',
        'date': day,
        'revision': 123,
        'done': true,
      });
      for (final body in [
        {'action': 'reset', 'seconds': 60, 'revision': 0},
        {'action': 'start', 'seconds': 300, 'revision': 0},
        {'action': 'start', 'revision': '0'},
        {'action': 'invalid', 'revision': 0},
      ]) {
        await request('/api/timer', token: token, status: 400, body: body);
      }
      await request('/api/wellness',
          token: token, status: 413, body: {'note': 'a' * 24576});
      await request('/api/wellness',
          token: token,
          status: 400,
          body: {'date': day, 'field': 'water', 'value': 8});
      await request('/api/wellness', token: token, status: 400, body: {
        'date': day,
        'field': 'journal',
        'expected': '',
        'value': 'x'
      });
      await request('/api/wellness',
          token: token,
          status: 409,
          body: {'date': day, 'field': 'water', 'expected': 0, 'value': 9});
      expect(store.localWebWellness(DateTime.parse(day))['water'], 0);
      expect(store.dashboardFocus.revision, 0);
      expect(store.getAllTasksByDate(includeJournal: false), isEmpty);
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
        {...draft, 'minute': -1},
        {...draft, 'minute': 1440},
        {...draft, 'minute': 30.5},
        {...draft, 'routine': 'daily'},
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
