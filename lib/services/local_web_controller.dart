import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'hive_service.dart';
import 'local_web_server.dart';

/// Owned by the main screen. A session survives in-app navigation only.
class LocalWebController extends ChangeNotifier {
  LocalWebController(this._store);
  static const _channel = MethodChannel('momentum/local_web');
  // ADB must preserve this port so the browser's Host and Origin stay exact.
  static const emulatorPort = 8765;
  final HiveService _store;
  LocalWebServer? _server;
  Timer? _monitor;
  int _generation = 0;
  bool _checking = false;
  bool _busy = false;
  String? _message;
  List<LocalWebNetwork> _choices = [];

  bool get allowed => kDebugMode && _store.localWebAllowed;
  bool get busy => _busy;
  String? get message => _message;
  String? get url => _server?.url;
  String? get code => _server?.code;
  String? get peer => _server?.peer;
  bool get usingAdb => _server?.network.ip.isLoopback ?? false;
  List<LocalWebNetwork> get choices => _choices;

  Future<List<LocalWebNetwork>> _networks() async {
    final values = await _channel.invokeListMethod<Object?>('interfaces');
    final result = <LocalWebNetwork>[];
    for (final value in values ?? const []) {
      if (value
          case {
            'name': String name,
            'address': String ip,
            'prefix': int prefix
          }) {
        try {
          result.add(LocalWebNetwork(name, ip, prefix));
        } on FormatException {
          // Ignore unsupported addresses rather than trying a different transport.
        }
      }
    }
    return result;
  }

  Future<void> start([LocalWebNetwork? choice]) async {
    if (_busy || _server != null || !allowed) return;
    final attempt = ++_generation;
    _busy = true;
    _message = null;
    _choices = [];
    notifyListeners();
    var emulator = false;
    try {
      emulator = const bool.fromEnvironment('MOMENTUM_EMULATOR') ||
          await _channel.invokeMethod<bool>('isEmulator') == true;
      if (_generation != attempt) return;
      final LocalWebNetwork network;
      if (emulator) {
        network = LocalWebNetwork.loopback(port: emulatorPort);
      } else {
        final granted = await _channel.invokeMethod<bool>('requestAccess');
        if (_generation != attempt) return;
        if (granted != true) {
          _message =
              'Allow local network access in Android settings to connect.';
          return;
        }
        final options = await _networks();
        if (_generation != attempt) return;
        if (options.isEmpty ||
            (choice != null && !options.any(choice.matches))) {
          _message =
              'No supported address found. Connect to Wi-Fi or turn on your hotspot, then retry.';
          return;
        }
        if (choice == null && options.length > 1) {
          _choices = options;
          return;
        }
        network = choice ?? options.single;
      }
      final server = await LocalWebServer.start(
        network: network,
        store: _store,
        changed: notifyListeners,
        closed: (message) {
          if (_generation == attempt) _reset(message);
        },
      );
      if (_generation != attempt || !allowed) {
        await server.stop();
        return;
      }
      _server = server;
      unawaited(_setKeepScreenOn(true));
      _monitor =
          Timer.periodic(const Duration(seconds: 5), (_) => _check(server));
    } catch (_) {
      if (_generation == attempt) {
        _message = emulator
            ? 'Could not start Local Web. Check that port $emulatorPort is free inside the emulator.'
            : 'Could not start Local Web. Check Wi-Fi and local network access.';
      }
    } finally {
      if (_generation == attempt) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> _check(LocalWebServer server) async {
    if (_checking) return;
    _checking = true;
    try {
      if (!allowed) {
        await server.stop('Your storage changed. Start again.');
        return;
      }
      if (server.network.ip.isLoopback) return;
      final networks = await _networks().timeout(const Duration(seconds: 4));
      if (!networks.any(server.network.matches)) {
        await server.stop('Your network or storage changed. Start again.');
      }
    } catch (_) {
      await server.stop('Network unavailable. Start again.');
    } finally {
      _checking = false;
    }
  }

  Future<void> _setKeepScreenOn(bool keepOn) async {
    try {
      await _channel.invokeMethod<void>('setKeepScreenOn', keepOn);
    } catch (error) {
      debugPrint('Local Web could not update the screen timeout: $error');
    }
  }

  void stop([String message = 'Sharing stopped.']) {
    if (_server != null || _busy || _choices.isNotEmpty) {
      _reset(message);
    }
  }

  void _reset(String message, {bool notify = true}) {
    _generation++;
    _monitor?.cancel();
    _monitor = null;
    final server = _server;
    _server = null;
    _busy = false;
    _message = message;
    _choices = [];
    if (server != null) {
      unawaited(_setKeepScreenOn(false));
      unawaited(server.stop());
    }
    if (notify) notifyListeners();
  }

  @override
  void dispose() {
    _reset('', notify: false);
    super.dispose();
  }
}
