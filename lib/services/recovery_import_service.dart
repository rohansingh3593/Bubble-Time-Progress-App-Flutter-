import 'dart:convert';
import 'package:hive/hive.dart';
import '../models/task_model.dart';
import '../models/journal_entry.dart';
import 'hive_service.dart';
import 'recovery_import_journal.dart';

/// Only reviewed tasks and journals are materialized in this first version.
/// Other sections are archived until their model mappings are verified.
class RecoveryImportService {
  static const sections = [
    'tasks',
    'journals',
    'rewards',
    'productivity',
    'instructions',
    'settings'
  ];
  static const archiveKey = '__recovery_reviewed_sections_v1__';
  static final _activeImports = Expando<bool>();
  final Box<List> box;
  RecoveryImportService(this.box);

  static String requiredText(Map row, String key) {
    final value = row[key];
    if (value is! String || value.trim().isEmpty) {
      throw FormatException('Invalid $key');
    }
    return value;
  }

  static String textField(Map row, String key) {
    final value = row[key];
    if (value is! String) throw FormatException('Invalid $key');
    return value;
  }

  static int intField(Map row, String key) {
    final value = row[key];
    if (value is! int || value < 0) throw FormatException('Invalid $key');
    return value;
  }

  static bool boolField(Map row, String key) {
    final value = row[key];
    if (value is! bool) throw FormatException('Invalid $key');
    return value;
  }

  static DateTime dateField(Map row) {
    final raw = requiredText(row, 'date');
    final value = DateTime.tryParse(raw);
    if (value == null ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw) ||
        value.toIso8601String().split('T').first != raw) {
      throw const FormatException('Expected exact YYYY-MM-DD date');
    }
    return value;
  }

  static Map<String, List<Map>> parse(String input) {
    final decoded = jsonDecode(input);
    if (decoded is! Map ||
        decoded['schema'] != 1 ||
        decoded['source'] != 'com.example.momentum' ||
        decoded['sections'] is! Map) {
      throw const FormatException('Invalid reviewed recovery bundle');
    }
    return _parseSections(decoded['sections'] as Map);
  }

  static Map<String, List<Map>> _parseSections(Map source) {
    final result = <String, List<Map>>{};
    for (final section in sections) {
      final rows = source[section];
      if (rows is! List) throw FormatException('Missing $section');
      final ids = <String>{};
      result[section] = rows.map<Map>((row) {
        if (row is! Map ||
            row['reviewed'] != true ||
            row['evidence'] is! List ||
            (row['evidence'] as List).isEmpty ||
            !(row['evidence'] as List)
                .every((e) => e is String && e.isNotEmpty)) {
          throw FormatException('Unreviewed $section record');
        }
        if (!ids.add(requiredText(row, 'id'))) {
          throw FormatException('Duplicate id in $section');
        }
        return row;
      }).toList();
    }
    return result;
  }

  Map<String, List<Map>> archivedSections() {
    final stored = box.get(archiveKey);
    if (stored == null) return const {};
    if (stored.length != 1 || stored.single is! String) {
      throw const FormatException('Invalid reviewed recovery archive');
    }
    final decoded = jsonDecode(stored.single as String);
    if (decoded is! Map) {
      throw const FormatException('Invalid reviewed recovery archive');
    }
    return _parseSections(decoded)
      ..remove('tasks')
      ..remove('journals');
  }

  Map<String, List> plan(String input) {
    final records = parse(input);
    return _wasImported(records) ? {} : _plan(records);
  }

  bool _wasImported(Map<String, List<Map>> records) {
    final archive = box.get(archiveKey);
    return archive != null &&
        archive.length == 1 &&
        archive.single == jsonEncode(records);
  }

  Map<String, List> _plan(Map<String, List<Map>> records) {
    final writes = <String, List>{};
    final existingIds = <String>{};
    for (final key in box.keys) {
      if (key is String && DateTime.tryParse(key) != null) {
        for (final task in (box.get(key) ?? []).whereType<Task>()) {
          existingIds.add(task.id);
        }
      }
    }
    for (final row in records['tasks']!) {
      final date = dateField(row);
      final key = date.toIso8601String().split('T').first;
      final id = 'recovery:${requiredText(row, 'id')}';
      if (existingIds.contains(id)) {
        throw FormatException('Task already imported: $id');
      }
      final task = Task(
        id: id,
        task: requiredText(row, 'task'),
        dueDate: date,
        description: textField(row, 'description'),
        category: requiredText(row, 'category'),
        priority: requiredText(row, 'priority'),
        status: requiredText(row, 'status'),
        done: boolField(row, 'done'),
        repeatTask: boolField(row, 'repeatTask'),
        preserveLegacySeries: true,
        repeatFrequency: row['repeatFrequency'] == null
            ? null
            : textField(row, 'repeatFrequency'),
        urgent: boolField(row, 'urgent'),
        important: boolField(row, 'important'),
        estimatedMinutes: intField(row, 'estimatedMinutes'),
        routineEnabled: boolField(row, 'routineEnabled'),
        delegatedTo:
            row['delegatedTo'] == null ? null : textField(row, 'delegatedTo'),
        hourSlot: row['hourSlot'] == null ? null : intField(row, 'hourSlot'),
        colorValue: intField(row, 'colorValue'),
      );
      if (task.hourSlot != null && task.hourSlot! > 23) {
        throw const FormatException('Invalid hour slot');
      }
      if (task.repeatTask && (task.repeatFrequency ?? '').isEmpty) {
        throw const FormatException('Missing repeat frequency');
      }
      writes.putIfAbsent(key, () => List.of(box.get(key) ?? [])).add(task);
    }
    for (final row in records['journals']!) {
      final date = dateField(row);
      final key = '__journal__${date.toIso8601String().split('T').first}';
      if (box.containsKey(key) || writes.containsKey(key)) {
        throw FormatException('Journal already exists for $key');
      }
      final completed = intField(row, 'completedTasks');
      final total = intField(row, 'totalTasks');
      if (completed > total) {
        throw const FormatException('Invalid journal counts');
      }
      writes[key] = JournalEntry(
        date: date,
        mood: requiredText(row, 'mood'),
        reflection: textField(row, 'reflection'),
        completedTasks: completed,
        totalTasks: total,
        productivityScore: intField(row, 'productivityScore'),
      ).toStorageList();
    }
    if (box.containsKey(archiveKey)) {
      throw const FormatException(
          'Bundle already imported; no overwrite allowed');
    }
    if (records.values.every((rows) => rows.isEmpty)) {
      throw const FormatException('No reviewed records');
    }
    writes[archiveKey] = [jsonEncode(records)];
    for (final section in [records['tasks']!, records['journals']!]) {
      for (final row in section) {
        writes[HiveService.dirtyProductivityKey(requiredText(row, 'date'))] =
            const [];
      }
    }
    return writes;
  }

  Future<void> importReviewed(String input) async {
    if (_activeImports[box] == true) {
      throw StateError('A recovery import is already in progress.');
    }
    _activeImports[box] = true;
    try {
      await recoverInterruptedImport(box);
      final writes = plan(input);
      if (writes.isNotEmpty) await applyRecoveryImport(box, writes);
    } finally {
      _activeImports[box] = null;
    }
  }
}
