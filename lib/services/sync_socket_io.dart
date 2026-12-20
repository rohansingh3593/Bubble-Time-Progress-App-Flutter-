import 'dart:io';

import 'package:web_socket_channel/io.dart';

bool isSyncTlsFailure(Object error) => error is TlsException;

bool isSyncNetworkFailure(Object error) => error is SocketException;

IOWebSocketChannel connectSyncSocket(Uri uri) {
  final client = _SyncHandshakeClient();
  final socket = WebSocket.connect(uri.toString(), customClient: client)
      .timeout(const Duration(seconds: 8))
      .whenComplete(() => client.close(force: true));
  return IOWebSocketChannel(socket);
}

// The WebSocket handshake opens a single HTTP request via its custom client.
class _SyncHandshakeClient implements HttpClient {
  final HttpClient _client = HttpClient();

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      (await _client.openUrl(method, url))..followRedirects = false;

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
