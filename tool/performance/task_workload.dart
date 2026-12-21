import 'dart:convert';
import 'dart:developer';

import 'package:hive/hive.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/hive_service.dart';

const volumes = [100, 1000, 5000, 10000];
const storageWarmups = 3;
const trials = 25;

// Flutter forwards print to both the host test runner and Android logcat.
// ignore: avoid_print
void emit(Map<String, Object> row) => print('MAGIC_PERF ${jsonEncode(row)}');

class TaskWorkload {
  TaskWorkload(this.count, this.storagePath, {HiveService? storage})
      : storage = storage ?? HiveService.instance;

  final int count;
  final String? storagePath;
  final HiveService storage;
  final today = DateTime.now();
  final samples = <String, List<int>>{};

  void record(String metric, int value) =>
      (samples[metric] ??= <int>[]).add(value);

  T sync<T>(String metric, T Function() action, {bool include = true}) {
    final clock = Stopwatch()..start();
    final result = Timeline.timeSync('MagicPerf.$metric', action);
    if (include) record(metric, clock.elapsedMicroseconds);
    return result;
  }

  Future<T> measure<T>(String metric, Future<T> Function() action,
      {bool include = true}) async {
    final trace = TimelineTask()..start('MagicPerf.$metric');
    final clock = Stopwatch()..start();
    try {
      final result = await action();
      if (include) record(metric, clock.elapsedMicroseconds);
      return result;
    } finally {
      trace.finish();
    }
  }

  Future<void> seed() async {
    if (storagePath != null) Hive.init(storagePath);
    await storage.init();
    final buckets = <String, List<Task>>{};
    for (var i = 0; i < count; i++) {
      final daysAgo = i < 8 ? 0 : 1 + (i - 8) % 365;
      final day = DateTime(today.year, today.month, today.day - daysAgo);
      final recurring = i >= 8 && i % 12 == 0;
      final complete = i >= 8 && i % 5 != 0;
      final id = 'perf-$i';
      final task = Task(
        id: id,
        task: 'Fixture task ${i.toString().padLeft(5, '0')}',
        description: 'Review the notes, confirm the owner, and follow up.',
        dueDate: day,
        category: i.isEven ? 'Work' : 'Personal',
        done: complete,
        status: complete ? 'Completed' : 'Not Started',
        urgent: i % 3 == 0,
        important: i % 4 == 0,
        repeatTask: recurring,
        repeatFrequency: recurring ? 'weekly' : null,
        recurringSeriesId: recurring ? 'routine-${i % 7}' : null,
        estimatedMinutes: 20,
        steps: !recurring && i % 5 == 0
            ? [
                TaskStep(id: '$id-first', name: 'Review the notes', minutes: 5),
                TaskStep(
                  id: '$id-next',
                  name: 'Confirm the owner',
                  parentId: '$id-first',
                  minutes: 15,
                ),
              ]
            : null,
      );
      (buckets[day.toIso8601String().split('T').first] ??= []).add(task);
    }
    await Hive.box<List>(storage.boxName).putAll({
      ...buckets,
      for (var offset = 0; offset < 30; offset++) ..._journalFixture(offset),
    });
    await Hive.close();
    await storage.init(); // Build the same derived data as a reopened user box.
    final seeded =
        buckets.values.fold(0, (total, tasks) => total + tasks.length);
    if (seeded != count ||
        storage.findStoredTask('perf-${count - 1}') == null) {
      throw StateError('Synthetic fixtures did not round-trip through Hive.');
    }
  }

  Map<String, List<dynamic>> _journalFixture(int offset) {
    final day = DateTime(today.year, today.month, today.day - offset);
    final entry = JournalEntry(
      date: day,
      mood: 'Neutral',
      reflection: 'Synthetic reflection for day $offset.',
      completedTasks: 3,
      totalTasks: 5,
      productivityScore: 60,
    );
    return {
      '__journal__${day.toIso8601String().split('T').first}':
          entry.toStorageList()
    };
  }

  Future<void> runStorage() async {
    final key = today.toIso8601String().split('T').first;
    for (var i = -storageWarmups; i < trials; i++) {
      final include = i >= 0;
      await Hive.close();
      final box = await measure('hive_open',
          () => Hive.openBox<List>(storage.boxName, crashRecovery: false),
          include: include);
      await box.close();
      await measure('storage_startup', storage.init, include: include);
      final raw = Hive.box<List>(storage.boxName);
      final day =
          sync('hive_bucket_read', () => raw.get(key), include: include);
      if (day?.length != 8) throw StateError('Missing expected day bucket.');
      await measure('hive_put_flush', () async {
        await raw.put('__benchmark_probe__', [i]);
        await raw.flush();
      }, include: include);
      final history = sync('task_history_read', storage.getAllTasksByDate,
          include: include);
      final occurrences = sync('today_occurrences',
          () => storage.getMasterTaskOccurrencesForDate(today),
          include: include);
      sync('task_title_search', () {
        final matches = storage
            .getAllTasksByDate(includeJournal: false)
            .values
            .expand((day) => day)
            .where((task) => task.task.toLowerCase().contains('fixture task 0'))
            .toList()
          ..sort((a, b) => a.dueDate.compareTo(b.dueDate));
        if (matches.isEmpty) throw StateError('Missing search results.');
      }, include: include);
      sync('daily_productivity',
          () => storage.calculateProductivitySnapshotForDate(today),
          include: include);
      if (history.isEmpty || occurrences.isEmpty) {
        throw StateError('Missing task history or Today occurrences.');
      }
      final original = sync(
          'find_today_task', () => storage.findStoredTask('perf-0')!,
          include: include);
      final older = sync('find_history_task',
          () => storage.findStoredTask('perf-${count - 1}')!,
          include: include);
      final newTask = original.copyWith(id: 'new-$i', task: 'Create trial $i');
      await measure(
          'create_task_service', () => storage.addTask(today, newTask),
          include: include);
      final edited = older.copyWith(task: 'Edit trial $i');
      // Exercise the same reference-based save path as the task editor.
      await measure(
          'edit_task_service', () => storage.saveTaskChanges(older, edited),
          include: include);
      if (storage.findStoredTask(newTask.id)?.task != newTask.task ||
          storage.findStoredTask(older.id)?.task != edited.task) {
        throw StateError(
            'Timed task write did not persist the expected value.');
      }
      await storage.saveTaskChanges(edited, older);
      await storage.deleteTaskByReference(newTask);
    }
    await Hive.close();
    await storage.init();
    if (storage.findStoredTask('perf-0')?.task != 'Fixture task 00000') {
      throw StateError('Unexpected task after reopening Hive.');
    }
  }

  Future<void> runTaskMutations() async {
    final source = DateTime(today.year, today.month, today.day);
    final destination = DateTime(today.year, today.month, today.day + 1);
    for (var i = -storageWarmups; i < trials; i++) {
      final include = i >= 0;
      final original =
          Task(id: 'mutation-$i', task: 'Create trial $i', dueDate: source);
      await measure(
          'create_task_service', () => storage.addTask(source, original),
          include: include);
      final edited = original.copyWith(task: 'Edit trial $i');
      await measure(
          'edit_task_service', () => storage.saveTaskChanges(original, edited),
          include: include);
      final moved = edited.copyWith(dueDate: destination);
      await measure(
          'move_task_service', () => storage.saveTaskChanges(edited, moved),
          include: include);
      final stored = storage.findStoredTask(moved.id);
      if (stored?.task != moved.task || stored?.dueDate != destination) {
        throw StateError(
            'Task ${moved.id} did not retain its edit and date after moving.');
      }
      final deleted = await measure(
          'delete_task_service', () => storage.deleteTaskByReference(moved),
          include: include);
      if (!deleted || storage.findStoredTask(moved.id) != null) {
        throw StateError('Task ${moved.id} remained visible after deletion.');
      }
    }
    await Hive.close();
    await storage.init();
    final stored = storage.getAllTasksByDate().values.expand((tasks) => tasks);
    final fixtureIds = stored
        .where((task) => task.id.startsWith('perf-'))
        .map((task) => task.id)
        .toSet();
    if (fixtureIds.length != count ||
        stored.any((task) => task.id.startsWith('mutation-'))) {
      throw StateError(
          'The reopened store did not match the synthetic task inventory.');
    }
  }

  void report() {
    for (final entry in samples.entries) {
      for (var start = 0; start < entry.value.length; start += 150) {
        emit({
          'count': count,
          'metric': entry.key,
          'values': entry.value.skip(start).take(150).toList(),
        });
      }
    }
  }
}
