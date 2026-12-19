@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/hive_indexed_db_web.dart';
import 'package:momentum/services/hive_migration_backup.dart';
import 'package:momentum/services/hive_service.dart';

class _BackupFaultAdapter extends TaskAdapter {
  _BackupFaultAdapter(this.shouldCorruptEstimate);

  final bool Function() shouldCorruptEstimate;

  @override
  void write(BinaryWriter writer, Task obj) {
    super.write(
      writer,
      shouldCorruptEstimate()
          ? obj.copyWith(
              magicEstimate: const TaskEstimate(
                low: 10,
                likely: 20,
                high: 40,
                assumptions: 'Changed during the backup write',
                uncertainty: 'Synthetic fault',
              ),
            )
          : obj,
    );
  }
}

void main() {
  var corruptEstimate = false;
  setUpAll(() {
    Hive.registerAdapter<Task>(_BackupFaultAdapter(() => corruptEstimate));
  });
  setUp(() {
    corruptEstimate = false;
  });

  test(
      'startup keeps a missing IndexedDB database absent when a snapshot exists',
      () async {
    final name = 'recovery_fixture_${DateTime.now().microsecondsSinceEpoch}';
    final snapshotName = '${name}_before_schema_4';
    addTearDown(() async {
      await Hive.close();
      await Hive.deleteBoxFromDisk(snapshotName);
      await Hive.deleteBoxFromDisk(name);
    });
    final box = await Hive.openBox<List>(name);
    await box.put('__fixture_options__', ['keep these settings']);
    await backupBeforeMigration(box, 4);
    await box.close();
    await Hive.deleteBoxFromDisk(name);
    expect(await indexedDbExists(name), isFalse);

    final service = HiveService.forTesting(
      boxName: name,
      apiBaseUrl: '',
      webSocketUrl: '',
      cloudSyncAvailable: false,
    );
    await expectLater(
      service.init(),
      throwsA(isA<HiveMigrationException>().having(
        (error) => error.message,
        'message',
        contains('active database is missing or empty'),
      )),
    );
    expect(await indexedDbExists(name), isFalse);
    final snapshot = await Hive.openBox<List>(snapshotName);
    expect(snapshot.get('__fixture_options__'), ['keep these settings']);
  });

  test('IndexedDB rejects a changed local estimate and verifies a safe retry',
      () async {
    final name = 'backup_fixture_${DateTime.now().microsecondsSinceEpoch}';
    const schema = 3;
    final backupName = '${name}_before_schema_$schema';
    final restoredName = '${name}_restored';
    const taskKey = '2024-02-29';
    const metadataKey = '__fixture_metadata__';
    const verifiedKey = '__momentum_backup_verified__';
    addTearDown(() async {
      await Hive.close();
      await Hive.deleteBoxFromDisk(restoredName);
      await Hive.deleteBoxFromDisk(backupName);
      await Hive.deleteBoxFromDisk(name);
    });

    final task = Task(
      id: 'fixture-task',
      legacyCloudId: 'fixture-cloud-id',
      recurringSeriesId: 'fixture-series',
      task: 'Synthetic planning task',
      description: 'Check the local storage contract',
      dueDate: DateTime.utc(2024, 2, 29, 14, 45),
      category: 'Fixture',
      delegatedTo: 'Fixture delegate',
      repeatTask: true,
      repeatFrequency: 'weekly',
      urgent: true,
      estimatedMinutes: 45,
      hourSlot: 14,
      routineEnabled: false,
      steps: [
        TaskStep(id: 'fixture-parent', name: 'Plan'),
        TaskStep(
          id: 'fixture-child',
          parentId: 'fixture-parent',
          name: 'Check assumptions',
          status: 'Completed',
          actualMinutes: 8,
          completedAt: DateTime.utc(2024, 2, 29, 14, 40),
        ),
      ],
      magicEstimate: const TaskEstimate(
        low: 15,
        likely: 25,
        high: 45,
        assumptions: 'Existing checklist',
        uncertainty: 'Review time',
        overridden: true,
      ),
    );
    final metadata = [
      'settings',
      <String, Object?>{
        'flags': [true, null, 'local'],
        'timestamp': DateTime.utc(2024, 2, 29),
      },
    ];
    var source = await Hive.openBox<List>(name);
    expect(source.path, isNull);
    await source.putAll({
      taskKey: [task],
      metadataKey: metadata
    });
    await source.close();
    source = await Hive.openBox<List>(name);

    corruptEstimate = true;
    await expectLater(
      backupBeforeMigration(source, schema),
      throwsA(isA<HiveMigrationException>()),
    );
    var backup = await Hive.openBox<List>(backupName);
    expect(backup.containsKey(verifiedKey), isFalse);
    expect((backup.get(taskKey)!.single as Task).magicEstimate?.likely, 20);
    expect((source.get(taskKey)!.single as Task).magicEstimate?.likely, 25);
    await backup.close();

    corruptEstimate = false;
    await backupBeforeMigration(source, schema);
    await Hive.close();
    backup = await Hive.openBox<List>(backupName);
    source = await Hive.openBox<List>(name);
    expect(
        backup.get(verifiedKey), [schema, matches(RegExp(r'^[0-9a-f]{64}$'))]);
    expect(backup.keys, unorderedEquals([taskKey, metadataKey, verifiedKey]));
    final expectedFields = TaskAdapter.persistedFields(task);
    expect(TaskAdapter.persistedFields(backup.get(taskKey)!.single as Task),
        expectedFields);
    expect(TaskAdapter.persistedFields(source.get(taskKey)!.single as Task),
        expectedFields);
    expect(backup.get(metadataKey), metadata);
    expect(source.get(metadataKey), metadata);

    var restored = await Hive.openBox<List>(restoredName);
    await restored.putAll(backup.toMap()..remove(verifiedKey));
    await restored.close();
    restored = await Hive.openBox<List>(restoredName);
    expect(restored.keys, unorderedEquals([taskKey, metadataKey]));
    expect(TaskAdapter.persistedFields(restored.get(taskKey)!.single as Task),
        expectedFields);
    expect(restored.get(metadataKey), metadata);

    // A previous verification marker must not authorize a damaged snapshot.
    await backup.put(metadataKey, ['changed since verification']);
    await backup.close();
    await expectLater(
      backupBeforeMigration(source, schema),
      throwsA(isA<HiveMigrationException>()),
    );
    expect(source.get(metadataKey), metadata);
    expect(restored.get(metadataKey), metadata);
  });
}
