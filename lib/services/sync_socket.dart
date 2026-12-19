import 'package:web_socket_channel/web_socket_channel.dart';

// The browser WebSocket handshake rejects redirects.
WebSocketChannel connectSyncSocket(Uri uri) => WebSocketChannel.connect(uri);
