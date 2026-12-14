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

  Stream<Map<String, dynamic>>? get events => _channel?.stream.map(
        (message) => jsonDecode(message as String) as Map<String, dynamic>,
      );

  Future<void> connect(
      {void Function(String event, Map<String, dynamic> data)? onEvent}) async {
    final channel = WebSocketChannel.connect(Uri.parse(websocketUrl));
    _channel = channel;

    channel.stream.listen((message) {
      final decoded = jsonDecode(message as String) as Map<String, dynamic>;
      final event = decoded['event'] as String? ?? '';
      final data = (decoded['data'] as Map?)?.cast<String, dynamic>() ?? {};

      onEvent?.call(event, data);
    }, onError: (Object _) {
      // REST sync remains available when the WebSocket connection drops.
    });
    await channel.ready.timeout(const Duration(seconds: 8));
    channel.sink.add(jsonEncode({
      'event': 'authenticate',
      'token': _apiClient.accessToken,
    }));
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

  void dispose() {
    _channel?.sink.close();
    _channel = null;
    _apiClient.close();
  }
}
