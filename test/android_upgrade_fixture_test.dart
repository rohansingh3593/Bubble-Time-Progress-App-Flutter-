import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';

import '../tool/ci/android_upgrade_fixture.dart' as fixture;
import '../tool/ci/android_upgrade_manifest.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('synthetic manifest matches after migration and a second cold open',
      () async {
    final directory = await Directory.systemTemp.createTemp('upgrade-fixture');
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    final cache =
        await Directory('${directory.path}${Platform.pathSeparator}cache')
            .create();
    Hive.init(directory.path);

    HiveService openService() => HiveService.forTesting(
        boxName: 'upgradeFixture',
        apiBaseUrl: 'https://invalid.invalid',
        webSocketUrl: 'wss://invalid.invalid/ws',
        cloudSyncAvailable: false);
    var service = openService();
    await service.init(storagePath: directory.path);
    var box = Hive.box<List>(service.boxName);
    await fixture.seed(service, box, cache);
    final before = await UpgradeManifest.capture(service, box,
        cache: cache, migrated: false, rankDate: fixture.day);
    expect(before.schema, 4);
    expect(before.counts['tasks'], 1501);
    expect(before.counts['attachments'], 3);
    expect(before.counts['pending_sync'], 2);
    final restoredBaseline = UpgradeManifest.fromJson(before.toJson());

    for (var boot = 0; boot < 2; boot++) {
      await box.close();
      service = openService();
      await service.init(storagePath: directory.path);
      box = Hive.box<List>(service.boxName);
      final after = await UpgradeManifest.capture(service, box,
          cache: cache, migrated: true, rankDate: fixture.day);
      after.verifyAgainst(restoredBaseline, expectedSchema: 5);
      expect(after.digest, before.digest);
    }

    // Mutate an existing field without changing any record counts.
    final key = fixture.day.toIso8601String().split('T').first;
    final task =
        (box.get(key)!.single as Task).copyWith(description: 'Changed');
    await box.put(key, [task]);
    final changed = await UpgradeManifest.capture(service, box,
        cache: cache, migrated: true, rankDate: fixture.day);
    expect(changed.counts, before.counts);
    expect(changed.digest, isNot(before.digest));
    expect(() => changed.verifyAgainst(restoredBaseline, expectedSchema: 5),
        throwsStateError);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
