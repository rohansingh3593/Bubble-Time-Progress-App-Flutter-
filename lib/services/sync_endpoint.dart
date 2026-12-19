import 'package:flutter/foundation.dart';

bool validSyncEndpoint(String input,
    {bool websocket = false, bool secureOnly = false}) {
  final uri = Uri.tryParse(input);
  final secureScheme = websocket ? 'wss' : 'https';
  final debugScheme = websocket ? 'ws' : 'http';
  return uri != null &&
      uri.host.isNotEmpty &&
      !uri.authority.contains('@') &&
      !uri.hasFragment &&
      !uri.hasQuery &&
      !RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(input) &&
      (uri.scheme == secureScheme ||
          (!secureOnly && kDebugMode && uri.scheme == debugScheme));
}
