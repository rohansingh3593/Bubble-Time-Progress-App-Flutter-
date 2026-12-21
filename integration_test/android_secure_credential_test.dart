import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:momentum/services/cloud_sync_credentials.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android Keystore preserves credentials after a blocked write',
      (tester) async {
    const explicitlyEnabled =
        bool.fromEnvironment('MOMENTUM_TEST_ANDROID_CREDENTIALS');
    if (!explicitlyEnabled || !Platform.isAndroid || !kDebugMode) {
      fail('Run this test only on a dedicated Android debug emulator.');
    }

    final files = await getApplicationSupportDirectory();
    final sandbox = await files.parent.resolveSymbolicLinks();
    final parts =
        Directory(sandbox).uri.pathSegments.where((part) => part.isNotEmpty);
    if (parts.lastOrNull != 'com.example.momentum.dev') {
      fail(
          'The credential test requires the com.example.momentum.dev package.');
    }

    final encryptedFile = File('$sandbox/no_backup/cloud-sync-credential.v1');
    if (await encryptedFile.exists() ||
        await File('${encryptedFile.path}.new').exists() ||
        await File('${encryptedFile.path}.bak').exists()) {
      fail('The credential test requires an empty credential store.');
    }

    final store = platformCloudSyncCredentialStore()!;
    expect(await store.read(), isNull);
    final random = Random.secure();
    final token =
        base64Url.encode(List<int>.generate(24, (_) => random.nextInt(256)));
    final fixture = CloudSyncCredential(
      apiBaseUrl: 'https://android-credential-qa.invalid',
      webSocketUrl: 'wss://android-credential-qa.invalid/ws',
      owner: 'synthetic-android-credential-fixture',
      token: token,
      expiresAt: DateTime.utc(2040),
    );

    try {
      await store.write(fixture);
      final saved = await store.read();
      // Avoid including even the synthetic token in test failure output.
      expect(saved?.token == token, isTrue);
      expect(saved?.apiBaseUrl, fixture.apiBaseUrl);
      expect(saved?.webSocketUrl, fixture.webSocketUrl);
      expect(saved?.owner, fixture.owner);
      expect(saved?.expiresAt, fixture.expiresAt);

      final first = await encryptedFile.readAsBytes();
      final ciphertext = latin1.decode(first);
      expect(ciphertext.contains(token), isFalse);
      expect(ciphertext.contains(fixture.owner), isFalse);

      final blockedTarget = Directory('${encryptedFile.path}.new');
      await blockedTarget.create();
      final obstruction = await File('${blockedTarget.path}/fixture').create();
      try {
        await expectLater(
          store.write(fixture),
          throwsA(isA<PlatformException>().having(
            (error) => error.code,
            'error code',
            'credential_storage_error',
          )),
        );
        expect(listEquals(first, await encryptedFile.readAsBytes()), isTrue);
      } finally {
        await obstruction.delete();
        await blockedTarget.delete();
      }
      expect((await store.read())?.token == token, isTrue);

      await store.write(fixture);
      final second = await encryptedFile.readAsBytes();
      expect(listEquals(first, second), isFalse);
      expect((await store.read())?.token == token, isTrue);

      await blockedTarget.create();
      await obstruction.create();
      try {
        await expectLater(
          store.clear(),
          throwsA(isA<PlatformException>().having(
            (error) => error.code,
            'error code',
            'credential_storage_error',
          )),
        );
      } finally {
        await obstruction.delete();
        await blockedTarget.delete();
      }
      await store.clear();
    } finally {
      if ((await store.read())?.token == token) {
        await store.clear();
      }
    }
    expect(await store.read(), isNull);
    expect(await encryptedFile.exists(), isFalse);
  });
}
