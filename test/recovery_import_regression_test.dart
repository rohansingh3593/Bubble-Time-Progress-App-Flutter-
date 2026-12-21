import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_migration_backup.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/recovery_import_journal.dart';
import 'package:momentum/services/recovery_import_service.dart';

const _date = '2024-02-29';
const _intentKey = '__recovery_import_intent_v1__';
final _day = DateTime(2024, 2, 29);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('leap-day recovery restores journal and schedules exactly once',
      () async {
    final directory = await Directory.systemTemp.createTemp('momentum-import-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    final store = HiveService.forTesting(
      boxName: 'reviewed_import',
      apiBaseUrl: '',
      webSocketUrl: '',
    );
    await store.init();
    var box = Hive.box<List>('reviewed_import');
    final importer = RecoveryImportService(box);
    final bundle = _bundle(
      tasks: [
        _task(hourSlot: 0),
        _task(
            id: 'repeat',
            hourSlot: 23,
            repeat: true,
            repeatFrequency: 'Daily',
            delegatedTo: 'Ari'),
      ],
      journals: [_journal()],
      settings: [_reviewed('setting')..['value'] = 'archived only'],
    );

    final plan = importer.plan(bundle);
    expect(box.containsKey(_date), isFalse);
    expect(plan.keys, contains(HiveService.dirtyProductivityKey(_date)));
    await importer.importReviewed(bundle);
    await box.close();
    await store.init();
    box = Hive.box<List>('reviewed_import');

    final tasks = store
        .getTasksForDate(_day)
        .where((task) => !store.isDailyJournalTask(task))
        .toList();
    expect(tasks.map((task) => task.id), ['recovery:task', 'recovery:repeat']);
    expect(tasks.map((task) => task.hourSlot), [0, 23]);
    expect(tasks.last.repeatFrequency, 'Daily');
    expect(tasks.last.delegatedTo, 'Ari');
    expect(
        store.getJournalEntryForDate(_day)?.reflection, 'Original reflection');
    expect(store.getProductivitySnapshotForDate(_day).completedTasks, 3);
    expect(box.containsKey(HiveService.dirtyProductivityKey(_date)), isFalse);
    final archive =
        jsonDecode(box.get(RecoveryImportService.archiveKey)!.single as String)
            as Map;
    expect((archive['settings'] as List).single['value'], 'archived only');
    await RecoveryImportService(box).importReviewed(bundle);
    expect(store.getTasksForDate(_day), hasLength(3));
  });

  for (final invalid in <(String, String)>[
    ('non-object envelope', '[]'),
    (
      'unsupported format',
      '{"schema":2,"source":"com.example.momentum","sections":{}}'
    ),
    ('foreign application', '{"schema":1,"source":"foreign","sections":{}}'),
    (
      'missing section',
      '{"schema":1,"source":"com.example.momentum","sections":{}}'
    ),
    ('empty bundle', _bundle()),
    ('invalid row', _bundle(tasks: [null])),
    ('empty evidence', _bundle(tasks: [_task()..['evidence'] = []])),
    (
      'non-text evidence',
      _bundle(tasks: [
        _task()..['evidence'] = [1]
      ])
    ),
    ('blank ID', _bundle(tasks: [_task(id: '  ')])),
    ('duplicate ID', _bundle(tasks: [_task(), _task()])),
    ('overflow date', _bundle(tasks: [_task()..['date'] = '2023-02-29'])),
    (
      'non-date timestamp',
      _bundle(tasks: [_task()..['date'] = '${_date}T23:00:00'])
    ),
    ('non-text description', _bundle(tasks: [_task()..['description'] = 5])),
    ('non-boolean completion', _bundle(tasks: [_task()..['done'] = 'true'])),
    ('negative minutes', _bundle(tasks: [_task()..['estimatedMinutes'] = -1])),
    ('hour after 23', _bundle(tasks: [_task(hourSlot: 24)])),
    ('missing cadence', _bundle(tasks: [_task(repeat: true)])),
    ('invalid journal counts', _bundle(journals: [_journal(completed: 2)])),
    (
      'duplicate journal date',
      _bundle(journals: [_journal(), _journal(id: 'journal-2')])
    ),
  ]) {
    test('rejects ${invalid.$1} before writing any recovery rows', () async {
      final box = _ImportBox();
      await expectLater(
        RecoveryImportService(box).importReviewed(invalid.$2),
        throwsFormatException,
      );
      expect(box.records, isEmpty);
      expect(box.writes, 0);
    });
  }

  test('journal conflict and an existing archive both prevent overwrites',
      () async {
    const journalKey = '__journal__$_date';
    final box = _ImportBox({
      journalKey: ['existing journal'],
      RecoveryImportService.archiveKey: ['old archive'],
    });
    final importer = RecoveryImportService(box);
    await expectLater(
      importer
          .importReviewed(_bundle(tasks: [_task()], journals: [_journal()])),
      throwsA(isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('Journal already exists'),
      )),
    );
    await expectLater(
      importer.importReviewed(_bundle(tasks: [_task()])),
      throwsA(isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('Bundle already imported'),
      )),
    );
    expect(box.records, {
      journalKey: ['existing journal'],
      RecoveryImportService.archiveKey: ['old archive'],
    });
    expect(box.writes, 0);
  });

  test('failed flush restores existing rows and allows a retry', () async {
    final existing = Task(id: 'existing', task: 'Personal task', dueDate: _day);
    final box = _ImportBox({
      _date: [existing]
    })
      ..failOnFlush = 2;
    final input = _bundle(tasks: [_task()], journals: [_journal()]);
    final importer = RecoveryImportService(box);
    await expectLater(
        importer.importReviewed(input), throwsA(isA<FileSystemException>()));
    expect(box.records, {
      _date: [existing]
    });
    expect(box.flushes, 4);

    await importer.importReviewed(input);
    expect(
      box.get(_date)!.whereType<Task>().map((task) => task.id),
      [existing.id, 'recovery:task'],
    );
    expect(box.get(RecoveryImportService.archiveKey), isNotNull);
  });

  test('a concurrent reviewed import is rejected and its retry is idempotent',
      () async {
    final reachedFlush = Completer<void>();
    final resumeFlush = Completer<void>();
    final box = _ImportBox({
      '__retained_settings__': [
        {'theme': 'dark', 'scenicWallpaper': true},
      ],
    })
      ..beforeFirstFlush = () {
        reachedFlush.complete();
        return resumeFlush.future;
      };
    final input = _bundle(tasks: [_task()], journals: [_journal()]);
    final firstImport = RecoveryImportService(box).importReviewed(input);
    try {
      await reachedFlush.future;
      expect(box.containsKey(_intentKey), isTrue);
      expect(box.containsKey(_date), isFalse);
      await expectLater(
        RecoveryImportService(box).importReviewed(input),
        throwsStateError,
      );
      expect(box.writes, 0);
    } finally {
      resumeFlush.complete();
      await firstImport;
    }

    final committed = Map.of(box.records);
    expect(
        committed.keys,
        unorderedEquals([
          _date,
          '__journal__$_date',
          '__retained_settings__',
          RecoveryImportService.archiveKey,
          HiveService.dirtyProductivityKey(_date),
        ]));
    expect(box.get(_date)!.cast<Task>().single.id, 'recovery:task');
    expect(box.writes, 1);
    await RecoveryImportService(box).importReviewed(input);
    expect(box.records, committed);
    expect(box.writes, 1);
  });

  for (final (description, invalidEntry) in <(String, Object?)>[
    ('malformed entry', ['broken', null]),
    (
      'duplicate destination',
      [
        'restorable',
        null,
        ['different']
      ]
    ),
    (
      'intent key as destination',
      [
        _intentKey,
        null,
        ['different']
      ]
    ),
    (
      'non-list before image',
      [
        'unrelated',
        12,
        ['different']
      ]
    ),
    (
      'conflicting current row',
      [
        'unrelated',
        ['older'],
        ['different']
      ]
    ),
  ]) {
    test('interrupted import refuses rollback after $description', () async {
      final before = <String, List>{
        'restorable': ['landed'],
        'unrelated': [
          {
            'nested': [true, null]
          },
        ],
        _intentKey: [
          [
            'restorable',
            ['before'],
            ['landed'],
          ],
          invalidEntry,
        ],
      };
      final box = _ImportBox(before);

      await expectLater(
        recoverInterruptedImport(box),
        throwsA(isA<HiveMigrationException>()),
      );
      expect(box.records, before);
      expect(box.checkpoints, isEmpty);
    });
  }

  test('startup recovers an interruption at every import write boundary',
      () async {
    final directory = await Directory.systemTemp.createTemp('momentum-import-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    final existing = Task(id: 'existing', task: 'Personal task', dueDate: _day);
    final existingRecords = {
      _date: [existing],
      '__unrelated_settings__': ['preserved'],
    };
    final bundle = _bundle(
      tasks: [_task(), _task(id: 'next')..['date'] = '2024-03-01'],
      journals: [_journal()],
      settings: [_reviewed('preserve-archive')],
    );
    final box = _ImportBox(existingRecords);
    await RecoveryImportService(box).importReviewed(bundle);
    final failed = _ImportBox(existingRecords)..failOnFlush = 2;
    await expectLater(RecoveryImportService(failed).importReviewed(bundle),
        throwsA(isA<FileSystemException>()));
    expect(box.checkpoints.length, greaterThan(4));
    final checkpoints = [...box.checkpoints, ...failed.checkpoints];
    for (final (index, snapshot) in checkpoints.indexed) {
      final name = 'interrupted_$index';
      if (!Hive.isAdapterRegistered(0)) Hive.registerAdapter(TaskAdapter());
      final reopened = await Hive.openBox<List>(name);
      await reopened.putAll(snapshot);
      await reopened.close();
      final store = HiveService.forTesting(
          boxName: name, apiBaseUrl: '', webSocketUrl: '');
      for (var restart = 0; restart < 2; restart++) {
        await store.init();
        final persisted = Hive.box<List>(name);
        final materialized = persisted.get(_date)!.whereType<Task>().toList();
        final committed = snapshot.length == box.records.length &&
            snapshot.keys.every(box.records.containsKey);
        expect(
          materialized.map((task) => task.id),
          committed ? ['existing', 'recovery:task'] : ['existing'],
          reason: 'checkpoint $index, restart $restart',
        );
        expect(materialized.first.task, 'Personal task');
        expect(persisted.get('__unrelated_settings__'), ['preserved']);
        expect(store.getJournalEntryForDate(_day)?.reflection,
            committed ? 'Original reflection' : null);
        expect(
            persisted.containsKey(RecoveryImportService.archiveKey), committed);
        expect(persisted.get('2024-03-01')?.whereType<Task>().single.id,
            committed ? 'recovery:next' : null);
        await persisted.close();
      }
    }
  });

  test('startup preserves later edits when an import journal is pending',
      () async {
    final directory = await Directory.systemTemp.createTemp('momentum-import-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    const name = 'interrupted_with_edits';
    final store =
        HiveService.forTesting(boxName: name, apiBaseUrl: '', webSocketUrl: '');
    await store.init();
    final box = Hive.box<List>(name);
    final original = Task(id: 'existing', task: 'Original', dueDate: _day);
    final recovered =
        Task(id: 'recovery:new', task: 'Recovered', dueDate: _day);
    await box.put(_intentKey, [
      [
        _date,
        [original],
        [original, recovered],
      ],
    ]);
    await box.put(_date, [original.copyWith(task: 'Later edit'), recovered]);
    await box.close();

    await expectLater(store.init(), throwsA(isA<HiveMigrationException>()));
    final saved = await Hive.openBox<List>(name);
    expect(saved.get(_date)!.cast<Task>().map((task) => task.task),
        ['Later edit', 'Recovered']);
    expect(saved.containsKey(_intentKey), isTrue);
  });
}

Map<String, Object?> _reviewed(String id) => {
      'id': id,
      'reviewed': true,
      'evidence': ['review capture']
    };

Map<String, Object?> _task({
  String id = 'task',
  int? hourSlot,
  bool repeat = false,
  String? repeatFrequency,
  String? delegatedTo,
}) =>
    {
      ..._reviewed(id),
      'date': _date,
      'task': 'Restore task',
      'description': '',
      'category': 'Personal',
      'priority': 'Medium',
      'status': 'Completed',
      'done': true,
      'repeatTask': repeat,
      'repeatFrequency': repeatFrequency,
      'urgent': false,
      'important': true,
      'estimatedMinutes': 10,
      'routineEnabled': true,
      'delegatedTo': delegatedTo,
      'hourSlot': hourSlot,
      'colorValue': 0xff112233,
    };

Map<String, Object?> _journal({String id = 'journal', int completed = 1}) => {
      ..._reviewed(id),
      'date': _date,
      'mood': 'Happy',
      'reflection': 'Original reflection',
      'completedTasks': completed,
      'totalTasks': 1,
      'productivityScore': 10,
    };

String _bundle({
  List<Object?> tasks = const [],
  List<Object?> journals = const [],
  List<Object?> settings = const [],
}) =>
    jsonEncode({
      'schema': 1,
      'source': 'com.example.momentum',
      'sections': {
        for (final section in RecoveryImportService.sections) section: const [],
        'tasks': tasks,
        'journals': journals,
        'settings': settings,
      },
    });

class _ImportBox implements Box<List> {
  _ImportBox([Map<dynamic, List> initial = const {}]) : records = {...initial};

  final Map<dynamic, List> records;
  Future<void> Function()? beforeFirstFlush;
  int? failOnFlush;
  int writes = 0;
  int flushes = 0;
  final checkpoints = <Map<dynamic, List>>[];

  void checkpoint() => checkpoints.add(Map.of(records));

  @override
  Iterable<dynamic> get keys => records.keys;

  @override
  bool containsKey(dynamic key) => records.containsKey(key);

  @override
  List? get(dynamic key, {List? defaultValue}) => records[key] ?? defaultValue;

  @override
  Future<void> putAll(Map<dynamic, List> entries) async {
    writes++;
    for (final entry in entries.entries) {
      records[entry.key] = entry.value;
      checkpoint();
    }
  }

  @override
  Future<void> put(dynamic key, List value) async {
    records[key] = value;
    checkpoint();
  }

  @override
  Future<void> delete(dynamic key) async {
    records.remove(key);
    checkpoint();
  }

  @override
  Future<void> flush() async {
    flushes++;
    checkpoint();
    if (flushes == 1) await beforeFirstFlush?.call();
    if (flushes == failOnFlush) {
      throw const FileSystemException('Write could not be flushed');
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
