import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'api_client.dart';
import 'recovery_diagnostics.dart';
import 'sync_endpoint.dart';
import 'sync_socket.dart' if (dart.library.io) 'sync_socket_io.dart';

class SyncService {
  SyncService({
    this.websocketUrl = 'wss://api.momentum.com/ws',
    required ApiClient apiClient,
    this.heartbeatInterval = const Duration(seconds: 30),
    this.heartbeatTimeout = const Duration(seconds: 10),
  }) : _apiClient = apiClient;

  final String websocketUrl;
  final ApiClient _apiClient;
  final Duration heartbeatInterval;
  final Duration heartbeatTimeout;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _heartbeat;
  Timer? _pongDeadline;
  Future<void> _socketShutdown = Future<void>.value();
  bool _disposed = false;
  bool isConnected = false;

  Future<void> connect({
    void Function(String event, Map<String, dynamic> data)? onEvent,
    void Function()? onDisconnected,
  }) async {
    if (_disposed || _channel != null) {
      throw StateError(
          'The live synchronization connection is already in use.');
    }
    if (!validSyncEndpoint(websocketUrl, websocket: true)) {
      throw const FormatException('The sync WebSocket URL is invalid.');
    }
    final channel = connectSyncSocket(Uri.parse(websocketUrl));
    _channel = channel;
    final authenticated = Completer<bool>();

    void disconnected() {
      if (!identical(channel, _channel)) return;
      _stopHeartbeat();
      if (!authenticated.isCompleted) authenticated.complete(false);
      if (!isConnected) return;
      unawaited(disconnectSocket());
      onDisconnected?.call();
    }

    _subscription = channel.stream.listen((message) {
      if (!identical(channel, _channel)) return;
      try {
        if (message is! String) {
          throw const FormatException('Expected a text WebSocket message.');
        }
        final decoded = jsonDecode(message);
        if (decoded is! Map<String, dynamic> || decoded['event'] is! String) {
          throw const FormatException('Invalid WebSocket event envelope.');
        }
        final event = decoded['event'];
        if (event == 'authenticated' && !authenticated.isCompleted) {
          isConnected = true;
          authenticated.complete(true);
        } else if (isConnected && event == 'pong') {
          _pongDeadline?.cancel();
          _pongDeadline = null;
        } else if (isConnected && event is String) {
          final data = decoded['data'];
          if (data is Map<String, dynamic>) onEvent?.call(event, data);
        }
      } on FormatException catch (error, stackTrace) {
        // An invalid notification cannot affect local task data.
        recordRecoveryFailure('sync.socket.message', error, stackTrace,
            category: SyncFailureCategory.invalidResponse.name);
      }
    }, onError: (Object error, StackTrace stackTrace) {
      recordRecoveryFailure('sync.socket.stream', error, stackTrace,
          category: syncFailureCategory(error).name);
      disconnected();
    }, onDone: disconnected);

    try {
      await channel.ready.timeout(const Duration(seconds: 8));
      if (!identical(channel, _channel)) {
        throw WebSocketChannelException('The live connection was closed.');
      }
      channel.sink.add(jsonEncode({
        'event': 'authenticate',
        'token': _apiClient.accessToken,
      }));
      if (!await authenticated.future.timeout(const Duration(seconds: 8)) ||
          !isConnected) {
        throw WebSocketChannelException(
            'The live connection ended before authentication.');
      }
      _heartbeat = Timer.periodic(heartbeatInterval, (_) {
        if (!identical(channel, _channel) || _pongDeadline != null) return;
        try {
          channel.sink.add('{"event":"ping"}');
          _pongDeadline = Timer(heartbeatTimeout, () {
            recordRecoveryFailure('sync.socket.heartbeat',
                TimeoutException('The heartbeat expired.'), null,
                category: SyncFailureCategory.timeout.name);
            disconnected();
          });
        } on StateError catch (error, stackTrace) {
          recordRecoveryFailure('sync.socket.heartbeat', error, stackTrace);
          disconnected();
        }
      });
    } catch (_) {
      if (identical(channel, _channel)) await disconnectSocket();
      rethrow;
    }
  }

  void _stopHeartbeat() {
    _heartbeat?.cancel();
    _pongDeadline?.cancel();
    _heartbeat = null;
    _pongDeadline = null;
  }

  Future<void> disconnectSocket() {
    _stopHeartbeat();
    isConnected = false;
    final subscription = _subscription;
    final channel = _channel;
    _subscription = null;
    _channel = null;
    if (channel != null) {
      _socketShutdown = _closeSocket(channel, subscription);
    }
    return _socketShutdown;
  }

  Future<void> dispose() {
    _disposed = true;
    _apiClient.close();
    return disconnectSocket();
  }

  Future<void> _closeSocket(WebSocketChannel channel,
      StreamSubscription<dynamic>? subscription) async {
    try {
      await Future.wait<void>([
        if (subscription != null) subscription.cancel(),
        channel.sink.close().then<void>((_) {}),
      ]).timeout(const Duration(seconds: 2));
    } catch (error, stackTrace) {
      recordRecoveryFailure('sync.socket.close', error, stackTrace);
    }
  }
}
