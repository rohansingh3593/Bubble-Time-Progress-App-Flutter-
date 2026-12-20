import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum CloudSyncCredentialState { sessionOnly, saving, saveFailed, saved }

class CloudSyncCredential {
  const CloudSyncCredential({
    required this.apiBaseUrl,
    required this.webSocketUrl,
    required this.owner,
    required this.token,
    required this.expiresAt,
  });

  final String apiBaseUrl;
  final String webSocketUrl;
  final String owner;
  final String token;
  final DateTime? expiresAt;

  bool get expired => expiresAt?.isAfter(DateTime.now()) == false;
}

abstract interface class CloudSyncCredentialStore {
  Future<CloudSyncCredential?> read();
  Future<void> write(CloudSyncCredential credential);
  Future<void> clear();
}

CloudSyncCredentialStore? platformCloudSyncCredentialStore() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? const _AndroidCredentialStore()
        : null;

class _AndroidCredentialStore implements CloudSyncCredentialStore {
  const _AndroidCredentialStore();

  static const _channel = MethodChannel('momentum/cloud_sync_credentials');

  @override
  Future<CloudSyncCredential?> read() async {
    final encoded = await _channel.invokeMethod<String>('read');
    if (encoded == null) return null;
    final Object? data;
    try {
      data = jsonDecode(encoded);
    } on FormatException catch (_, stackTrace) {
      // JSON decoding errors can include the input, which contains the token.
      Error.throwWithStackTrace(
          const FormatException('Invalid saved sync credential'), stackTrace);
    }
    if (data
        case final Map<String, dynamic> values &&
            {
              'apiBaseUrl': final String apiBaseUrl,
              'webSocketUrl': final String webSocketUrl,
              'owner': final String owner,
              'token': final String token,
            }) {
      final expiry = values['expiresAt'];
      final expiresAt = expiry is String ? DateTime.tryParse(expiry) : null;
      if (expiry == null || expiresAt != null) {
        return CloudSyncCredential(
          apiBaseUrl: apiBaseUrl,
          webSocketUrl: webSocketUrl,
          owner: owner,
          token: token,
          expiresAt: expiresAt,
        );
      }
    }
    throw const FormatException('Invalid saved sync credential');
  }

  @override
  Future<void> write(CloudSyncCredential credential) =>
      _channel.invokeMethod<void>(
          'write',
          jsonEncode({
            'apiBaseUrl': credential.apiBaseUrl,
            'webSocketUrl': credential.webSocketUrl,
            'owner': credential.owner,
            'token': credential.token,
            'expiresAt': credential.expiresAt?.toUtc().toIso8601String(),
          }));

  @override
  Future<void> clear() => _channel.invokeMethod<void>('clear');
}
