import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/recovery_import_service.dart';

void main() {
  test('reviewed task imported once, existing records preserved', () async {
    final dir = await Directory.systemTemp.createTemp('momentum-recovery-test');
    Hive.init(dir.path);
    if (!Hive.isAdapterRegistered(0)) Hive.registerAdapter(TaskAdapter());
    if (!Hive.isAdapterRegistered(1)) Hive.registerAdapter(TaskStepAdapter());
    final storage = HiveService.forTesting(
        boxName: 'recovery_test', apiBaseUrl: '', webSocketUrl: '');
    await storage.init();
    final box = Hive.box<List>('recovery_test');
    try {
      await box.put('2026-01-01', [Task(task: 'Existing', dueDate: DateTime(2026, 1, 1))]);
      final sections = {for (final name in RecoveryImportService.sections) name: <Map>[]};
      sections['tasks']!.add({
        'id': 'task-1', 'reviewed': true, 'evidence': ['capture-1'],
        'date': '2026-01-01', 'task': 'Recovered', 'description': '',
        'category': 'Personal', 'priority': 'Medium', 'status': 'Completed',
        'done': true, 'repeatTask': false, 'repeatFrequency': null,
        'urgent': false, 'important': false, 'estimatedMinutes': 10,
        'routineEnabled': true, 'colorValue': 4280191205,
      });
      final input = jsonEncode({'schema': 1, 'source': 'com.example.momentum', 'sections': sections});
      final service = RecoveryImportService(box);
      await service.importReviewed(input);
      expect(box.get('2026-01-01')!.whereType<Task>().map((t) => t.task), ['Existing', 'Recovered']);
      await storage.refreshProductivitySnapshotsFromTasks(onlyMissing: true);
      expect(storage.getLifetimeProductivityStats().totalPoints, greaterThan(0));
      expect(() => service.plan(input), throwsFormatException);
      expect(box.get('2026-01-01')!.length, 2);
    } finally {
      await box.close();
      await dir.delete(recursive: true);
    }
  });

  test('unreviewed data rejected', () {
    final sections = {for (final name in RecoveryImportService.sections) name: <Map>[]};
    sections['tasks']!.add({'id': 'x', 'reviewed': false, 'evidence': ['capture']});
    expect(() => RecoveryImportService.parse(jsonEncode({
      'schema': 1, 'source': 'com.example.momentum', 'sections': sections,
    })), throwsFormatException);
  });
}
