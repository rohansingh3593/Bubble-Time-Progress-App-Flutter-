import 'package:web_socket_channel/web_socket_channel.dart';

// The browser WebSocket handshake rejects redirects.
WebSocketChannel connectSyncSocket(Uri uri) => WebSocketChannel.connect(uri);

bool isSyncTlsFailure(Object error) => false;

bool isSyncNetworkFailure(Object error) => false;
