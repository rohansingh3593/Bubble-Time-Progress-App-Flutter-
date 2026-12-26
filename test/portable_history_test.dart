import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/hive_schema_migration.dart';
import 'package:momentum/services/portable_records.dart';

void main() {
  const marker = '__meta_schema_version__';
  late Directory root;
  late Box<List> box;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('history_');
    Hive.init(root.path);
    Hive.registerAdapter(TaskAdapter(), override: true);
    Hive.registerAdapter(TaskStepAdapter(), override: true);
    box = await Hive.openBox<List>('history');
  });

  tearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<void> upgrade() =>
      migrateHiveSchema(box, recoverPendingTaskMove: () async {});

  for (var schema = 0; schema <= currentHiveSchemaVersion; schema++) {
    test('upgrade from marker $schema retains IDs across cold starts',
        () async {
      const bucket = '2024-02-29';
      if (schema > 0) await box.put(marker, [schema]);
      await box.put(bucket, [
        for (var i = 0; i < 2; i++)
          Task(
            id: 'id-$i',
            task: 'Common title',
            description: 'Distinct notes $i',
            dueDate: DateTime.parse(bucket),
          ),
      ]);
      await upgrade();
      expect(box.get(marker), [currentHiveSchemaVersion]);
      final expected = PortableRecords.digest(box.toMap().cast<String, List>());
      for (var reopen = 0; reopen < 2; reopen++) {
        await box.close();
        box = await Hive.openBox<List>('history');
        await upgrade();
        final tasks = box.get(bucket)!.cast<Task>();
        expect(tasks.map((t) => t.id), ['id-0', 'id-1']);
        expect(tasks.map((t) => t.description),
            ['Distinct notes 0', 'Distinct notes 1']);
        expect(
            PortableRecords.digest(box.toMap().cast<String, List>()), expected);
      }
    });
  }

  test('two years of history retain every persisted field', () async {
    final records = <String, List>{
      marker: [currentHiveSchemaVersion],
    };
    for (var i = 0; i < 731; i++) {
      final day = DateTime(2023, 1, 1 + i);
      records[day.toIso8601String().split('T').first] = [
        Task(
          id: 'task-$i',
          task: 'Practice',
          dueDate: day,
          done: i.isEven,
          steps: [TaskStep(id: 'step-$i', name: 'Rehearse')],
        ),
      ];
    }
    await box.putAll(records);
    final stage = await root.createTemp('stage_');
    await PortableRecords.export(box, stage, '0.0.1+1');
    final target = await root.createTemp('target_');
    final restored = await PortableRecords.verify(stage, target);
    expect(restored.length, records.length);
    expect(PortableRecords.digest(restored), PortableRecords.digest(records));
  });
}
