import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:momentum/services/cloud_sync_credentials.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/recovery_import_service.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android Keystore preserves credentials after a blocked write',
      (tester) async {
    final encryptedFile = await _emptyCredentialFile();
    final store = platformCloudSyncCredentialStore()!;
    expect(await store.read(), isNull);
    final fixture = _syntheticCredential();
    final token = fixture.token;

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

  testWidgets('Android reviewed recovery preserves explicit disconnect',
      (tester) async {
    final encryptedFile = await _emptyCredentialFile();
    final nativeStore = platformCloudSyncCredentialStore()!;
    expect(await nativeStore.read(), isNull);
    final credential = _syntheticCredential();
    final directory =
        await Directory.systemTemp.createTemp('momentum_recovery_');
    const boxName = 'android_credential_recovery';
    var sessionRequests = 0;

    Future<HiveService> openService(CloudSyncCredentialStore store) async {
      final service = HiveService.forTesting(
        boxName: boxName,
        apiBaseUrl: credential.apiBaseUrl,
        webSocketUrl: credential.webSocketUrl,
        credentialStore: store,
      );
      await service.init(storagePath: directory.path);
      await service.cloudSessionRestoration;
      return service;
    }

    try {
      await http.runWithClient(() async {
        await openService(nativeStore);
        final initialBox = Hive.box<List>(boxName);
        // Seed the account binding from a previously connected synthetic profile.
        await initialBox.put('__meta_cloud_account__', [
          credential.apiBaseUrl,
          credential.owner,
        ]);
        await initialBox.close();
        await nativeStore.write(credential);
        final ciphertext = await encryptedFile.readAsBytes();
        final backup = jsonEncode({
          'schema': 1,
          'source': 'com.example.momentum',
          'sections': {
            for (final section in RecoveryImportService.sections) section: [],
            'settings': [
              {
                'id': 'connected-settings',
                'reviewed': true,
                'evidence': ['Synthetic connected settings'],
                'cloudSyncEnabled': true,
              },
            ],
            'journals': [
              {
                'id': 'old-journal',
                'reviewed': true,
                'evidence': ['Synthetic journal'],
                'date': '2026-12-09',
                'mood': 'Good',
                'reflection': 'Reviewed backup journal',
                'completedTasks': 1,
                'totalTasks': 1,
                'productivityScore': 100,
              },
            ],
          },
        });

        final service = await openService(_FailBeforeClear(nativeStore));
        expect(sessionRequests, 1);
        await service.disconnectCloudSync();
        expect(service.cloudDisconnectRetryNeeded, isTrue);
        final box = Hive.box<List>(boxName);
        final importer = RecoveryImportService(box);
        await importer.importReviewed(backup);
        expect(importer.archivedSections()['settings'], hasLength(1));
        await box.close();

        final reopened = await openService(nativeStore);
        expect(sessionRequests, 1);
        expect(reopened.cloudDisconnectRetryNeeded, isTrue);
        expect(reopened.getAllJournalEntries().single.reflection,
            'Reviewed backup journal');
        expect((await nativeStore.read())?.token == credential.token, isTrue);
        expect(
            listEquals(ciphertext, await encryptedFile.readAsBytes()), isTrue);
      },
          () => MockClient((request) async {
                expect(request.url.path, '/sync/session');
                expect(
                    request.headers['authorization'] ==
                        'Bearer ${credential.token}',
                    isTrue);
                sessionRequests++;
                // Stop before the WebSocket phase. Every HTTP request stays in process.
                return http.Response('{}', 400);
              }));
    } finally {
      if (Hive.isBoxOpen(boxName)) await Hive.box<List>(boxName).close();
      if ((await nativeStore.read())?.token == credential.token) {
        await nativeStore.clear();
      }
      await directory.delete(recursive: true);
    }
  });
}

Future<File> _emptyCredentialFile() async {
  const enabled = bool.fromEnvironment('MOMENTUM_TEST_ANDROID_CREDENTIALS');
  if (!enabled || !Platform.isAndroid || !kDebugMode) {
    fail('Run this test only on a dedicated Android debug emulator.');
  }
  final files = await getApplicationSupportDirectory();
  final sandbox = await files.parent.resolveSymbolicLinks();
  final parts =
      Directory(sandbox).uri.pathSegments.where((part) => part.isNotEmpty);
  if (parts.lastOrNull != 'com.example.momentum.dev') {
    fail('The credential test requires the com.example.momentum.dev package.');
  }
  final encryptedFile = File('$sandbox/no_backup/cloud-sync-credential.v1');
  for (final suffix in ['', '.new', '.bak']) {
    if (await FileSystemEntity.type('${encryptedFile.path}$suffix',
            followLinks: false) !=
        FileSystemEntityType.notFound) {
      fail('The credential test requires an empty credential store.');
    }
  }
  return encryptedFile;
}

CloudSyncCredential _syntheticCredential() {
  final random = Random.secure();
  return CloudSyncCredential(
    apiBaseUrl: 'https://android-credential-qa.invalid',
    webSocketUrl: 'wss://android-credential-qa.invalid/ws',
    owner: 'synthetic-android-credential-fixture',
    token: base64Url.encode(List<int>.generate(24, (_) => random.nextInt(256))),
    expiresAt: DateTime.utc(2040),
  );
}

class _FailBeforeClear implements CloudSyncCredentialStore {
  _FailBeforeClear(this._nativeStore);

  final CloudSyncCredentialStore _nativeStore;

  @override
  Future<CloudSyncCredential?> read() => _nativeStore.read();

  @override
  Future<void> write(CloudSyncCredential credential) =>
      _nativeStore.write(credential);

  @override
  Future<void> clear() async {
    // Simulate cleanup failing before either the AtomicFile or keystore changes.
    throw PlatformException(code: 'credential_storage_error');
  }
}
