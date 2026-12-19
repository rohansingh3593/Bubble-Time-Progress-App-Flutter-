import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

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
    final data = jsonDecode(encoded) as Map<String, dynamic>;
    final expiry = data['expiresAt'] as String?;
    return CloudSyncCredential(
      apiBaseUrl: data['apiBaseUrl'] as String,
      webSocketUrl: data['webSocketUrl'] as String,
      owner: data['owner'] as String,
      token: data['token'] as String,
      expiresAt: expiry == null ? null : DateTime.parse(expiry),
    );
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
