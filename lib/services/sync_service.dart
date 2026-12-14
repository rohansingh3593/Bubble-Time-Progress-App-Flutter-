import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'api_client.dart';

class SyncService {
  SyncService({
    this.websocketUrl = 'wss://api.momentum.com/ws',
    required ApiClient apiClient,
  }) : _apiClient = apiClient;

  final String websocketUrl;
  final ApiClient _apiClient;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  bool isConnected = false;

  Stream<Map<String, dynamic>>? get events => _channel?.stream.map(
        (message) => jsonDecode(message as String) as Map<String, dynamic>,
      );

  Future<void> connect({
    void Function(String event, Map<String, dynamic> data)? onEvent,
    void Function()? onDisconnected,
  }) async {
    final channel = WebSocketChannel.connect(Uri.parse(websocketUrl));
    _channel = channel;
    final authenticated = Completer<bool>();

    void disconnected() {
      if (!authenticated.isCompleted) authenticated.complete(false);
      if (!isConnected) return;
      isConnected = false;
      onDisconnected?.call();
    }

    _subscription = channel.stream.listen((message) {
      if (message is! String) return;
      try {
        final decoded = jsonDecode(message);
        if (decoded is! Map<String, dynamic>) return;
        final event = decoded['event'];
        if (event == 'authenticated' && !authenticated.isCompleted) {
          isConnected = true;
          authenticated.complete(true);
        } else if (isConnected && event is String) {
          final data = decoded['data'];
          if (data is Map<String, dynamic>) onEvent?.call(event, data);
        }
      } on FormatException {
        // An invalid notification cannot affect local task data.
      }
    }, onError: (Object _) => disconnected(), onDone: disconnected);
    await channel.ready.timeout(const Duration(seconds: 8));
    channel.sink.add(jsonEncode({
      'event': 'authenticate',
      'token': _apiClient.accessToken,
    }));
    if (!await authenticated.future.timeout(const Duration(seconds: 8))) {
      throw StateError('Live synchronization authentication failed.');
    }
  }

  Future<void> updateTaskTime({
    required String taskId,
    required String title,
    required String startTime,
    required String endTime,
  }) async {
    await _apiClient.updateTaskTime(
      taskId: taskId,
      title: title,
      startTime: startTime,
      endTime: endTime,
    );
  }

  Future<void> completeTask(String taskId) async {
    await _apiClient.completeTask(taskId);
  }

  Future<void> dispose() async {
    isConnected = false;
    final subscription = _subscription;
    final channel = _channel;
    _subscription = null;
    _channel = null;
    _apiClient.close();
    try {
      await Future.wait<void>([
        if (subscription != null) subscription.cancel(),
        if (channel != null) channel.sink.close().then<void>((_) {}),
      ]).timeout(const Duration(seconds: 2));
    } on Exception {
      // The disconnected session can no longer receive or send task updates.
    }
  }
}
