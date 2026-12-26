import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../utils/calendar_dates.dart';
import 'hive_service.dart';

/// A private IPv4 interface or the emulator's IPv4 loopback. Never bind all interfaces.
class LocalWebNetwork {
  LocalWebNetwork(this.name, String address, this.prefix)
      : ip = InternetAddress(address),
        port = 0 {
    if (!_private(ip) || prefix < 8 || prefix > 30) {
      throw const FormatException('Invalid local network');
    }
  }

  LocalWebNetwork.loopback({this.port = 0})
      : name = 'loopback',
        ip = InternetAddress.loopbackIPv4,
        prefix = 32;

  final String name;
  final InternetAddress ip;
  final int prefix;
  final int port;

  static bool _private(InternetAddress address) {
    final b = address.rawAddress;
    return b.length == 4 &&
        (b[0] == 10 ||
            (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
            (b[0] == 192 && b[1] == 168));
  }

  bool contains(InternetAddress other) {
    if (ip.isLoopback) return ip == other;
    if (!_private(other)) return false;
    final a = ip.rawAddress;
    final b = other.rawAddress;
    for (var i = 0; i < 4; i++) {
      final shift = (8 * (i + 1) - prefix).clamp(0, 8);
      if ((a[i] >> shift) != (b[i] >> shift)) return false;
    }
    return true;
  }

  bool matches(LocalWebNetwork other) =>
      ip == other.ip && prefix == other.prefix && name == other.name;
}

class LocalWebServer {
  LocalWebServer._(this._http, this.network, this._store, this._assets,
      this._changed, this._closed, Duration pairingTimeout) {
    _code = _random.nextInt(100000000).toString().padLeft(8, '0');
    // The emulator launcher uses this identifier to open one tab per start.
    // It grants no access to pairing or task data.
    _openId = List.generate(
            16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    _timer = Timer(pairingTimeout, () => stop('Code expired. Start again.'));
    _updates = _store.getBoxListenable()..addListener(_markChanged);
    _http.idleTimeout = const Duration(seconds: 8);
    _http.listen(_serve, onError: (Object error) {
      unawaited(stop('Connection interrupted.'));
    });
  }

  static Future<LocalWebServer> start({
    required LocalWebNetwork network,
    required HiveService store,
    required void Function() changed,
    required void Function(String message) closed,
    AssetBundle? bundle,
    Duration pairingTimeout = const Duration(minutes: 5),
  }) async {
    // No released app may start a plaintext listener, including via a
    // controller created outside the normal home screen.
    if (!kDebugMode) throw StateError('Encrypted pairing is required.');
    if (!store.localWebAllowed) throw StateError('Local storage required');
    final assets = <String, Uint8List>{};
    for (final file in _mime.keys) {
      final bytes = await (bundle ?? rootBundle).load('assets/local_web/$file');
      assets[file] =
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    }
    if (!store.localWebAllowed) throw StateError('Storage changed');
    final server = await HttpServer.bind(network.ip, network.port, backlog: 8);
    return LocalWebServer._(
        server, network, store, assets, changed, closed, pairingTimeout);
  }

  final HttpServer _http;
  final LocalWebNetwork network;
  final HiveService _store;
  // Explicit allowlist, including the offline artwork and typography.
  static const _mime = {
    'index.html': 'text/html; charset=utf-8',
    'style.css': 'text/css; charset=utf-8',
    'icons.js': 'text/javascript; charset=utf-8',
    'dashboard.js': 'text/javascript; charset=utf-8',
    'app.js': 'text/javascript; charset=utf-8',
    'morning.webp': 'image/webp',
    'dm.woff2': 'font/woff2',
    'dm-bold.woff2': 'font/woff2',
    'lora.woff2': 'font/woff2',
    'FONT-LICENSES.txt': 'text/plain; charset=utf-8',
  };
  final Map<String, Uint8List> _assets;
  late final Listenable _updates;
  int _generation = 0;
  void _markChanged() => _generation++;
  final void Function() _changed;
  final void Function(String) _closed;
  final _random = Random.secure();
  late final String _openId;
  late Timer _timer;
  late String _code;
  String? _token;
  String? _peer;
  bool _stopped = false;
  int _attempts = 0;
  int _handling = 0;

  String get code => _code;
  String? get peer => _peer;
  String get url => 'http://${_http.address.address}:${_http.port}';
  bool get _active => !_stopped && _store.localWebAllowed;

  Future<void> stop([String message = 'Sharing stopped.']) async {
    if (_stopped) return;
    _stopped = true;
    _updates.removeListener(_markChanged);
    _code = '';
    _token = null;
    _peer = null;
    _timer.cancel();
    _closed(message);
    await _http.close(force: true);
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    response.persistentConnection = false;
    response.headers
      ..set('Cache-Control', 'no-store')
      ..set(
          'Content-Security-Policy',
          "default-src 'none'; script-src 'self'; "
              "style-src 'self'; connect-src 'self'; img-src 'self'; font-src 'self'; base-uri 'none'; "
              "frame-ancestors 'none'; form-action 'none'")
      ..set('Referrer-Policy', 'no-referrer')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('X-Frame-Options', 'DENY')
      ..set('Cross-Origin-Resource-Policy', 'same-origin');
    String? end;
    _handling++;
    try {
      try {
        if (_handling > 12) throw const _Rejected(429, 'Try again shortly.');
        end = await _route(request);
      } on _Rejected catch (e) {
        _json(response, {'error': e.message}, e.status);
      } on FormatException {
        _json(response, {'error': 'Invalid request.'}, 400);
      } on TimeoutException {
        _json(response, {'error': 'Request timed out.'}, 408);
      } on StateError {
        _json(
            response,
            {
              'error':
                  'Data changed or unavailable. Check your phone and try again.'
            },
            409);
      } catch (_) {
        _json(response, {'error': 'Could not process the request.'}, 500);
      }
      await response.close().timeout(const Duration(seconds: 5));
    } catch (_) {
      // A browser may close a tab or lose Wi-Fi while a response is in flight.
    } finally {
      _handling--;
      if (end != null) await stop(end);
    }
  }

  Future<String?> _route(HttpRequest request) async {
    final remote = request.connectionInfo?.remoteAddress;
    final headers = request.headers;
    final path = request.uri.path;
    final response = request.response;
    final origin = headers.value('origin');
    if (!_active ||
        remote == null ||
        !network.contains(remote) ||
        headers.value('host') != '${_http.address.address}:${_http.port}' ||
        (origin != null && origin != url) ||
        (request.method == 'POST' && origin != url)) {
      throw const _Rejected(403, 'Local access denied.');
    }
    if (network.ip.isLoopback && request.method == 'HEAD' && path == '/') {
      response.headers.set('X-Momentum-Local-Web', '1');
      if (_code.isNotEmpty) response.headers.set('X-Momentum-Open', _openId);
      response.contentLength = 0;
      return null;
    }
    if (request.method == 'GET' && !path.startsWith('/api/')) {
      final file = path == '/' ? 'index.html' : path.substring(1);
      final asset = _assets[file];
      if (asset == null) throw const _Rejected(404, 'Page not found.');
      if (network.ip.isLoopback && path == '/') {
        response.headers.set('X-Momentum-Local-Web', '1');
      }
      response.headers.contentType = ContentType.parse(_mime[file]!);
      response.contentLength = asset.length;
      response.add(asset);
      return null;
    }
    if (request.method == 'POST' && path == '/api/pair') {
      final body = await _body(request);
      if (!_active || _code.isEmpty) {
        throw const _Rejected(
            403, 'Restart Local Web on your phone to pair again.');
      }
      if (body['code'] != _code) {
        if (++_attempts < 5) {
          throw const _Rejected(401, 'Check the code on your phone.');
        }
        _code = '';
        _json(
            response, {'error': 'Too many attempts. Restart Local Web.'}, 429);
        return 'Too many pairing attempts. Start again.';
      }
      _code = '';
      _peer = remote.address;
      _token = base64Url.encode(List.generate(32, (_) => _random.nextInt(256)));
      _timer.cancel();
      _timer = Timer(const Duration(hours: 1), () => stop('Session expired.'));
      _changed();
      _json(response, {'token': _token});
      return null;
    }
    final token = _token;
    bool authorized() =>
        token != null && token == _token && remote.address == _peer && _active;
    if (!authorized() || headers.value('authorization') != 'Bearer $token') {
      throw const _Rejected(401, 'Pair with your phone first.');
    }
    if (request.method == 'GET' && path == '/api/week') {
      final params = request.uri.queryParameters;
      final now = DateTime.now();
      final selected = params['date'] == null ? now : _date(params['date']);
      // Idle polls only read the timer. Rebuild on a Hive event, a day
      // selection change or a minute boundary (including local midnight).
      final version = '${selected.year}-${selected.month}-${selected.day}:'
          '$_generation:${now.millisecondsSinceEpoch ~/ 60000}';
      if (version == params['version']) {
        _json(response,
            {'unchanged': true, 'timer': _store.dashboardFocus.toJson()});
      } else {
        _json(response, {
          ..._store.localWebWeek(selected),
          'version': version,
          'hour': now.hour,
          'summary': _store.localWebSummary(),
        });
      }
      return null;
    }
    if (request.method != 'POST') {
      throw const _Rejected(405, 'Unsupported method.');
    }
    final body = await _body(request,
        maxBytes: switch (path) {
          '/api/wellness' => 24576, // Previous and new notes with JSON escapes.
          '/api/tasks/edit' || '/api/complete' => 12288,
          _ => 4096,
        });
    if (!authorized()) throw const _Rejected(401, 'Session ended.');
    switch (path) {
      case '/api/disconnect':
        _token = null;
        _json(response, {'ok': true});
        return 'Laptop disconnected.';
      case '/api/tasks':
      case '/api/tasks/edit':
        final title = body['title'];
        final category = body['category'];
        final priority = body['priority'];
        final minute = body['minute'];
        final routine = body['routine'] ?? false;
        if (title is! String ||
            title.trim().isEmpty ||
            title.length > 160 ||
            title.contains(RegExp(r'[\x00-\x1f\x7f]')) ||
            category is! String ||
            routine is! bool ||
            priority is! String ||
            (path == '/api/tasks' &&
                !LocalWebTasks.priorities.contains(priority)) ||
            (minute != null &&
                (minute is! int || minute < 0 || minute >= 1440))) {
          throw const _Rejected(400, 'Check the title, time and priority.');
        }
        final date = _date(body['date']);
        if (path == '/api/tasks') {
          if (!_store.localWebCategories.contains(category)) {
            throw const _Rejected(400, 'Choose a task category.');
          }
          await _store.localWebAdd(
              date, title, category, priority, minute as int?, authorized,
              routine: routine);
        } else {
          final id = body['id'];
          final revision = body['revision'];
          if (id is! String ||
              id.isEmpty ||
              revision is! String ||
              revision.isEmpty ||
              !body.containsKey('minute')) {
            throw const _Rejected(400, 'Invalid task edit.');
          }
          await _store.localWebEdit(_date(body['from']), id, revision, date,
              title, category, priority, minute as int?, authorized);
        }
      case '/api/complete':
        final id = body['id'];
        final done = body['done'];
        final revision = body['revision'];
        if (id is! String ||
            id.isEmpty ||
            done is! bool ||
            (revision != null && revision is! String)) {
          throw const _Rejected(400, 'Invalid task.');
        }
        await _store.localWebComplete(_date(body['date']), id, done, authorized,
            revision: revision as String?);
      case '/api/wellness':
        final field = body['field'];
        if (field is! String ||
            !const {'water', 'energy', 'mood', 'note'}.contains(field) ||
            !body.containsKey('value') ||
            !body.containsKey('expected')) {
          throw const _Rejected(400, 'Invalid tracker update.');
        }
        await _store.localWebUpdateWellness(_date(body['date']), field,
            body['value'], body['expected'], authorized);
      case '/api/timer':
        final action = body['action'];
        final revision = body['revision'];
        final seconds = body['seconds'];
        if (action is! String ||
            !const {'start', 'pause', 'reset'}.contains(action) ||
            revision is! int ||
            (seconds != null &&
                (action != 'reset' ||
                    seconds is! int ||
                    !DashboardFocus.presets.contains(seconds)))) {
          throw const _Rejected(400, 'Invalid timer update.');
        }
        await _store.localWebTimer(
            action, revision, seconds as int?, authorized);
      default:
        throw const _Rejected(404, 'Unknown action.');
    }
    _json(response, {'ok': true});
    return null;
  }

  static DateTime _date(Object? value) {
    if (value is! String || !RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(value)) {
      throw const FormatException();
    }
    final date = DateTime.parse(value);
    if (!isSupportedCalendarDate(date) ||
        date.toIso8601String().substring(0, 10) != value) {
      throw const FormatException();
    }
    return date;
  }

  static Future<Map<String, dynamic>> _body(HttpRequest request,
      {int maxBytes = 4096}) async {
    if (request.headers.contentType?.mimeType != 'application/json') {
      throw const _Rejected(415, 'JSON required.');
    }
    if (request.contentLength < 0 || request.contentLength > maxBytes) {
      throw const _Rejected(413, 'Invalid request size.');
    }
    final value = jsonDecode(await utf8.decoder.bind(request).join().timeout(
          const Duration(seconds: 5),
        ));
    if (value is! Map<String, dynamic>) throw const FormatException();
    return value;
  }

  static void _json(HttpResponse response, Object data, [int status = 200]) {
    final encoded = jsonEncode(data);
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(encoded);
  }
}

class _Rejected implements Exception {
  const _Rejected(this.status, this.message);
  final int status;
  final String message;
}
