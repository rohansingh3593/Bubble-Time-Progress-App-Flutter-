import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/hive_migration_backup.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/local_recovery.dart';
import 'package:momentum/utils/task_time_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const schemaKey = '__meta_schema_version__';
  const dateKey = '2024-02-29';
  final day = DateTime(2024, 2, 29);
  late Directory directory;
  late File database;
  late HiveService service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('momentum_hive_upgrade_');
    database = File('${directory.path}${Platform.pathSeparator}tasksbox.hive');
    Hive.init(directory.path);
    service = HiveService.forTesting(
      boxName: 'tasksBox',
      apiBaseUrl: '',
      webSocketUrl: '',
      cloudSyncAvailable: false,
    );
    Hive.registerAdapter(TaskAdapter(), override: true);
    Hive.registerAdapter(TaskStepAdapter(), override: true);
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('startup repairs missing and dirty snapshots across legacy dates',
      () async {
    await service.init(storagePath: directory.path);
    final task = Task(
      id: 'leap-day-task',
      task: 'Review leap-day history',
      dueDate: day,
      status: 'Completed',
      done: true,
      urgent: true,
      important: true,
      estimatedMinutes: 60,
    );
    final journalDay = DateTime(2024, 3, 1);
    final journal = JournalEntry(
      date: journalDay,
      mood: 'Neutral',
      reflection: 'Historical reflection',
      completedTasks: 0,
      totalTasks: 0,
      productivityScore: 0,
    );
    await service.addTask(day, task);
    await service.saveJournalEntry(journal);
    final box = Hive.box<List>(service.boxName);
    final rawTasks = box.get(dateKey)!.cast<Task>();
    final taskFields = rawTasks.map(TaskAdapter.persistedFields).toList();
    const taskSnapshotKey = '__productivity_snapshot__2024-02-29';
    const journalSnapshotKey = '__productivity_snapshot__2024-03-01';
    final journalSnapshot = List.of(box.get(journalSnapshotKey)!);
    await box.delete(journalSnapshotKey);
    await box.flush();
    await Hive.close();
    await service.init(storagePath: directory.path);
    final restored = Hive.box<List>(service.boxName);
    expect(restored.get(journalSnapshotKey), journalSnapshot);

    final dirty = HiveService.dirtyProductivityKey(dateKey);
    await restored.putAll({
      taskSnapshotKey: journalSnapshot,
      dirty: const [],
    });
    await restored.flush();
    await Hive.close();
    await service.init(storagePath: directory.path);
    final reopened = Hive.box<List>(service.boxName);
    expect(reopened.get(dateKey)!.cast<Task>().map(TaskAdapter.persistedFields),
        taskFields);
    expect(reopened.get(journalSnapshotKey), journalSnapshot);
    expect(reopened.containsKey(dirty), isFalse);
    final repaired = service.getProductivitySnapshotForDate(day);
    expect(repaired.completedTasks, 1);
    expect(repaired.basePoints, 100);
  });

  test('task-only history keeps projected task IDs and search order', () async {
    await service.init(storagePath: directory.path);
    final first = Task(id: 'first', task: 'Find two', dueDate: day);
    final series = Task(
      id: 'template',
      task: 'Find two',
      dueDate: day,
      repeatTask: true,
      recurringSeriesId: 'fixture-series',
    );
    final terminal = series.copyWith(
      id: 'complete',
      done: true,
      status: 'Completed',
    );
    final previousDay = DateTime(2024, 2, 28);
    final historical = Task(
      id: 'older',
      task: 'FIND two',
      dueDate: DateTime.utc(2024, 2, 29, 8),
    );
    final box = Hive.box<List>(service.boxName);
    await box.putAll({
      dateKey: [first, series, terminal],
      '2024-02-28': [historical],
    });
    List<Task> search(Map<DateTime, List<Task>> history) => history.values
        .expand((tasks) => tasks)
        .where((task) => task.task.toLowerCase().contains('find two'))
        .toList()
      ..sort((a, b) => a.dueDate.compareTo(b.dueDate));

    final expected = search(service.getAllTasksByDate());
    final projected = service.getAllTasksByDate(includeJournal: false);
    final actual = search(projected);
    expect(actual.map((task) => task.id), ['older', 'first', 'complete']);
    expect(actual.map(TaskAdapter.persistedFields),
        expected.map(TaskAdapter.persistedFields));
    expect(
        projected[previousDay]!.single.dueDate, DateTime.utc(2024, 2, 28, 8));
    expect(
        box.get('2024-02-28')!.cast<Task>().single.dueDate, historical.dueDate);
  });

  test('step identity repair preserves nested links across cold restarts',
      () async {
    final child = TaskStep(id: 'child', parentId: 'parent', name: 'Child');
    final parent = TaskStep(id: 'parent', name: 'Parent');
    final first = Task(
      id: 'first',
      task: 'First routine',
      dueDate: day,
      repeatTask: true,
      recurringSeriesId: 'fixture-series',
      steps: [child, parent],
      magicEstimate: const TaskEstimate(
        low: 5,
        likely: 12,
        high: 20,
        assumptions: 'Fixture routine',
        uncertainty: 'Review duration',
      ),
    );
    final second = first.copyWith(id: 'second', task: 'Second routine');
    final box = await Hive.openBox<List>('tasksBox');
    await box.putAll({
      schemaKey: [3],
      dateKey: [first, second],
      '__unknown_metadata__': [
        'keep',
        {
          'nested': [17, null, true]
        }
      ],
    });
    await Hive.close();

    List<Map<int, Object?>>? baseline;
    for (var restart = 0; restart < 3; restart++) {
      await service.init(storagePath: directory.path);
      final upgraded = Hive.box<List>('tasksBox');
      expect(upgraded.get(schemaKey), [5]);
      final tasks = upgraded.get(dateKey)!.cast<Task>();
      expect(tasks.map((task) => task.id), ['first', 'second']);
      expect(tasks.first.steps!.map((step) => step.toMap()),
          first.steps!.map((step) => step.toMap()));
      expect(tasks.last.steps![0].parentId, tasks.last.steps![1].id);
      expect(
          taskStepTree(tasks.last.steps!).map((entry) => entry.depth), [0, 1]);
      expect(
          tasks.last.steps!.map((step) => step.id), isNot(['child', 'parent']));
      expect(tasks.map((task) => task.recurringSeriesId),
          ['fixture-series', 'fixture-series']);
      expect(tasks.map((task) => task.magicEstimate!.toMap()),
          [first.magicEstimate!.toMap(), first.magicEstimate!.toMap()]);
      expect(upgraded.get('__unknown_metadata__'), [
        'keep',
        {
          'nested': [17, null, true]
        }
      ]);
      final fields = tasks.map(TaskAdapter.persistedFields).toList();
      baseline ??= fields;
      expect(fields, baseline);
      await Hive.close();
    }
  });

  test('a corrupted verified snapshot blocks migration and allows safe retry',
      () async {
    final task = Task(id: 'retained', task: 'Synthetic task', dueDate: day);
    final box = await Hive.openBox<List>('tasksBox');
    await box.putAll({
      schemaKey: [1],
      dateKey: [task]
    });
    await backupBeforeMigration(box, 1);
    await Hive.close();
    final before = await database.readAsBytes();
    final backup = File('${database.path}.before-schema-1.backup');
    final knownGood = await backup.readAsBytes();
    final receipt = File('${backup.path}.sha256');
    expect(await receipt.readAsString(), matches(RegExp(r'^[0-9a-f]{64}\s+$')));
    await backup.writeAsBytes(knownGood.reversed.toList(), flush: true);

    await expectLater(
      service.init(storagePath: directory.path),
      throwsA(isA<HiveMigrationException>().having(
        (error) => error.message,
        'message',
        contains('backup could not be verified'),
      )),
    );
    expect(await database.readAsBytes(), before);

    await backup.writeAsBytes(knownGood, flush: true);
    await service.init(storagePath: directory.path);
    final upgraded = Hive.box<List>('tasksBox');
    expect(upgraded.get(schemaKey), [5]);
    expect(upgraded.get(dateKey)!.cast<Task>().single.id, task.id);
    expect(await backup.readAsBytes(), knownGood);
  });

  for (final (description, marker, expectedError) in [
    (
      'unknown marker text',
      ['unknown'],
      isA<HiveMigrationException>().having(
        (error) => error.message,
        'message',
        'The database version could not be read.',
      ),
    ),
    ('negative version', [-1], isA<HiveSchemaVersionException>()),
    ('future version', [100], isA<HiveSchemaVersionException>()),
  ]) {
    test('startup preserves exact Hive bytes with $description', () async {
      final task = Task(
        id: 'identifiable',
        legacyCloudId: 'mapped-remote',
        task: 'Retained task',
        dueDate: day,
        steps: [
          TaskStep(id: 'parent', name: 'Parent'),
          TaskStep(id: 'child', parentId: 'parent', name: 'Child'),
        ],
      );
      const metadataKey = '__legacy_fixture__';
      const metadata = [
        {
          'preserve': [null, true, 2]
        },
      ];
      var box = await Hive.openBox<List>('tasksBox');
      await box.putAll({
        schemaKey: marker,
        dateKey: [task],
        metadataKey: metadata,
      });
      await box.close();
      final originalBytes = await database.readAsBytes();

      await expectLater(
        service.init(storagePath: directory.path),
        throwsA(expectedError),
      );
      expect(await database.readAsBytes(), originalBytes);
      expect(
        await directory
            .list()
            .where((file) => file.path.endsWith('.backup'))
            .length,
        0,
      );

      // A supported historical marker can be stored as text.
      box = await Hive.openBox<List>('tasksBox');
      await box.put(schemaKey, ['4']);
      await box.close();
      await service.init(storagePath: directory.path);
      box = Hive.box<List>('tasksBox');
      expect(box.get(schemaKey), [5]);
      expect(box.get(metadataKey), metadata);
      expect(
        TaskAdapter.persistedFields(box.get(dateKey)!.cast<Task>().single),
        TaskAdapter.persistedFields(task),
      );
      expect(
        await File('${database.path}.before-schema-4.backup').exists(),
        isTrue,
      );
    });
  }

  test('a missing active database beside a snapshot is not recreated',
      () async {
    final box = await Hive.openBox<List>('tasksBox');
    await box.put(schemaKey, [1]);
    await backupBeforeMigration(box, 1);
    await Hive.close();
    final held = await database.rename('${database.path}.held');

    await expectLater(
      service.init(storagePath: directory.path),
      throwsA(isA<HiveMigrationException>().having(
        (error) => error.message,
        'message',
        contains('active database is missing or empty'),
      )),
    );
    expect(await database.exists(), isFalse);

    await held.rename(database.path);
    await service.init(storagePath: directory.path);
    expect(Hive.box<List>('tasksBox').get(schemaKey), [5]);
  });

  test('an out-of-space snapshot leaves the original ready for retry',
      () async {
    final box = await Hive.openBox<List>('tasksBox');
    await box.put(schemaKey, [4]);
    await box.flush();
    final before = await database.readAsBytes();
    await IOOverrides.runWithIOOverrides(
      () => expectLater(service.init(), throwsA(predicate(isStorageFull))),
      _DiskFullOnSnapshot(box.path!),
    );
    expect(await database.readAsBytes(), before);
    expect(await File('${database.path}.before-schema-4.backup').exists(),
        isFalse);

    await service.init(storagePath: directory.path);
    expect(Hive.box<List>('tasksBox').get(schemaKey), [5]);
  });

  test('a later attachment migration snapshots the current database', () async {
    final box = await Hive.openBox<List>('tasksBox');
    await box.put(schemaKey, [5]);
    await backupBeforeAttachmentMigration(box);
    final earlier = File('${database.path}.before-attachments-v1.backup');
    final before = await earlier.readAsBytes();
    await box.put('__fixture_attachment_metadata__', ['latest reference']);
    await box.flush();
    final latest = await database.readAsBytes();
    await backupBeforeAttachmentMigration(box);
    await backupBeforeAttachmentMigration(box);

    expect(await earlier.readAsBytes(), before);
    final later = await directory
        .list()
        .where((entry) =>
            entry is File &&
            entry.path.startsWith('${earlier.path}.') &&
            RegExp(r'\.[0-9a-f]{64}$').hasMatch(entry.path))
        .single as File;
    expect(await later.readAsBytes(), latest);
    expect(await File('${later.path}.sha256').exists(), isTrue);
  });

  test('an unsupported date row blocks startup before altering any rows',
      () async {
    final box = await Hive.openBox<List>('tasksBox');
    await box.putAll({
      dateKey: [Task(id: 'retained', task: 'Synthetic task', dueDate: day)],
      '2024-03-01': ['unsupported record'],
    });
    await Hive.close();
    final before = await database.readAsBytes();

    await expectLater(
      service.init(storagePath: directory.path),
      throwsA(isA<HiveMigrationException>().having(
        (error) => error.message,
        'message',
        contains('unsupported format'),
      )),
    );
    expect(await database.readAsBytes(), before);
  });

  test('an interrupted native frame stays on disk for verified recovery',
      () async {
    final box = await Hive.openBox<List>('tasksBox');
    await box.put(schemaKey, [4]);
    await backupBeforeMigration(box, 4);
    await Hive.close();
    final backup = File('${database.path}.before-schema-4.backup');
    final before = await backup.readAsBytes();
    await database.writeAsBytes([0xff, 0xff, 0xff], mode: FileMode.append);
    final interrupted = await database.readAsBytes();

    await expectLater(
      service.init(storagePath: directory.path),
      throwsA(isA<HiveMigrationException>().having(
        (error) => error.message,
        'message',
        contains('database could not be read'),
      )),
    );
    expect(await database.readAsBytes(), interrupted);
    expect(await backup.readAsBytes(), before);

    final restoreFolder = await directory.createTemp('verified_restore_');
    final restored = await backup
        .copy('${restoreFolder.path}${Platform.pathSeparator}tasksbox.hive');
    expect(await restored.readAsBytes(), before);
    final restoredBox = await openHiveWithoutCrashRecovery(
      'tasksBox',
      path: restoreFolder.path,
    );
    expect(restoredBox.get(schemaKey), [4]);
  });
}

final class _DiskFullOnSnapshot extends IOOverrides {
  _DiskFullOnSnapshot(this.sourcePath);

  final String sourcePath;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path == sourcePath ? _SnapshotCopyFailure(file) : file;
  }
}

class _SnapshotCopyFailure implements File {
  _SnapshotCopyFailure(this.file);

  final File file;

  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      file.openRead(start, end);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      file.open(mode: mode);

  @override
  Future<File> copy(String newPath) async => throw FileSystemException(
        'Synthetic storage limit',
        newPath,
        OSError('Storage capacity exceeded', Platform.isWindows ? 112 : 28),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
