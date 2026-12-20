import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/task_model.dart';
import '../utils/task_time_utils.dart';

enum ChecklistExportFormat {
  markdown('Markdown', 'md', 'text/markdown',
      'Nested checkboxes, notes, dates and durations.'),
  todoist('Todoist CSV', 'csv', 'text/csv',
      'Todoist imports open tasks and supports four levels. Original statuses are kept in descriptions.'),
  notion('Notion CSV', 'csv', 'text/csv',
      'Notion imports flat rows. Parent ID, depth and position describe the hierarchy.');

  const ChecklistExportFormat(
      this.label, this.extension, this.mime, this.details);

  final String label;
  final String extension;
  final String mime;
  final String details;

  String get fileName => 'momentum-checklist-${name.toLowerCase()}.$extension';
}

/// Builds an export from the same legacy-aware tree shown in Saved checklist.
String exportTaskChecklist(Task task, ChecklistExportFormat format) {
  final taskComplete = task.isCompleted;
  final due = task.dueDate.toIso8601String().split('T').first;
  final notes = taskDescriptionForEditing(task);
  final taskStatus = taskComplete ? 'Completed' : task.status;
  final entries = taskStepTree(taskSteps(task));
  final rows = <_ChecklistRow>[
    (
      id: task.id,
      parent: '',
      depth: 0,
      name: task.task,
      notes: notes,
      status: taskStatus,
      complete: taskComplete,
      planned: task.estimatedMinutes > 0 ? task.estimatedMinutes : null,
      actual: null,
      completedAt: null,
      important: task.important,
      urgent: task.urgent,
    ),
  ];
  final ancestors = <String>[task.id];
  for (final entry in entries) {
    final step = entry.step;
    rows.add((
      id: step.id,
      parent: ancestors[entry.depth],
      depth: entry.depth + 1,
      name: step.name,
      notes: step.description,
      status: step.status,
      complete: step.isCompleted,
      planned: step.minutes,
      actual: step.actualMinutes,
      completedAt: step.completedAt,
      important: step.important,
      urgent: step.urgent,
    ));
    ancestors.replaceRange(entry.depth + 1, ancestors.length, [step.id]);
  }

  return switch (format) {
    ChecklistExportFormat.markdown =>
      _markdown(rows, due, task.category, task.priority),
    ChecklistExportFormat.todoist =>
      _todoist(rows, due, task.category, task.priority),
    ChecklistExportFormat.notion =>
      _notion(rows, due, task.category, task.priority),
  };
}

typedef _ChecklistRow = ({
  String id,
  String parent,
  int depth,
  String name,
  String notes,
  String status,
  bool complete,
  int? planned,
  int? actual,
  DateTime? completedAt,
  bool urgent,
  bool important,
});

String _markdown(
    List<_ChecklistRow> rows, String due, String category, String priority) {
  final out = StringBuffer();
  for (final row in rows) {
    final indent = '    ' * row.depth;
    final state = row.complete ? 'x' : ' ';
    out.writeln(
        '$indent- [$state] ${_markdownText(row.name.replaceAll(RegExp(r'\s+'), ' '))}');
    final details = <String>[
      row.status,
      if (row.depth == 0) ...[
        'Date $due',
        'Category $category',
        'Priority $priority'
      ],
      if (row.planned case final planned?) '$planned min planned',
      if (row.actual case final actual?) '$actual min recorded',
      if (row.completedAt case final completedAt?)
        'Completed ${completedAt.toIso8601String()}',
      if (row.urgent) 'Urgent',
      if (row.important) 'Important',
    ];
    out.writeln('$indent  ${_markdownText(details.join(' · '))}');
    for (final line in row.notes.split(RegExp(r'\r?\n|\r'))) {
      if (line.trim().isNotEmpty) {
        out.writeln('$indent  ${_markdownText(line.trim())}');
      }
    }
  }
  return out.toString();
}

String _markdownText(String value) => value.replaceAllMapped(
    RegExp(r'[\\`*_{}\[\]<>#!|&]'), (char) => '\\${char[0]}');

String _todoist(
    List<_ChecklistRow> rows, String due, String category, String priority) {
  return _csv([
    [
      'TYPE',
      'CONTENT',
      'DESCRIPTION',
      'PRIORITY',
      'INDENT',
      'AUTHOR',
      'RESPONSIBLE',
      'DATE',
      'DATE_LANG',
      'TIMEZONE',
      'DURATION',
      'DURATION_UNIT',
      'DEADLINE',
      'DEADLINE_LANG',
    ],
    for (final row in rows)
      [
        'task',
        row.name,
        [
          if (row.notes.isNotEmpty) row.notes,
          'Momentum status: ${row.status}',
          if (row.depth == 0) 'Momentum category: $category',
          if (row.depth == 0) 'Momentum priority: $priority',
          if (row.actual case final actual?) 'Recorded minutes: $actual',
          if (row.completedAt case final completedAt?)
            'Completed at: ${completedAt.toIso8601String()}',
          if (row.depth > 3) 'Momentum depth: ${row.depth}',
        ].join('\n'),
        if (row.depth == 0)
          switch (priority.trim().toLowerCase()) {
            'high' => '1',
            'medium' => '2',
            'low' => '3',
            _ => '4',
          }
        else
          row.urgent && row.important
              ? '1'
              : row.urgent || row.important
                  ? '2'
                  : '4',
        '${(row.depth + 1).clamp(1, 4)}',
        '',
        '',
        row.depth == 0 ? due : '',
        row.depth == 0 ? 'en' : '',
        '',
        row.planned?.toString() ?? '',
        row.planned == null ? '' : 'minute',
        '',
        '',
      ],
  ]);
}

String _notion(
    List<_ChecklistRow> rows, String due, String category, String priority) {
  return _csv([
    [
      'Name',
      'ID',
      'Parent ID',
      'Position',
      'Depth',
      'Status',
      'Completed',
      'Description',
      'Planned minutes',
      'Recorded minutes',
      'Completed at',
      'Date',
      'Category',
      'Priority',
      'Urgent',
      'Important',
    ],
    for (final (index, row) in rows.indexed)
      [
        row.name,
        row.id,
        row.parent,
        '${index + 1}',
        '${row.depth}',
        row.status,
        row.complete.toString(),
        row.notes,
        row.planned?.toString() ?? '',
        row.actual?.toString() ?? '',
        row.completedAt?.toIso8601String() ?? '',
        row.depth == 0 ? due : '',
        row.depth == 0 ? category : '',
        row.depth == 0 ? priority : '',
        row.urgent.toString(),
        row.important.toString(),
      ],
  ]);
}

String _csv(List<List<String>> rows) {
  final output = StringBuffer();
  for (final row in rows) {
    output.write(row.map((value) {
      final protected = RegExp(r'^(?:[\t\r\n]|\s*[=+\-@＝＋－＠])').hasMatch(value)
          ? "'$value"
          : value;
      if (!protected.contains(RegExp('[,"\\r\\n]'))) return protected;
      return '"${protected.replaceAll('"', '""')}"';
    }).join(','));
    output.write('\r\n');
  }
  return output.toString();
}

const _exportChannel = MethodChannel('momentum/checklist_export');

bool get canSaveChecklistFile =>
    kIsWeb ||
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.android;

/// Returns false when the user cancels the system save dialog.
Future<bool> saveChecklistFile(
    ChecklistExportFormat format, String content) async {
  final bytes = Uint8List.fromList(utf8.encode(content));
  final file =
      XFile.fromData(bytes, mimeType: format.mime, name: format.fileName);
  if (kIsWeb) {
    await file.saveTo(format.fileName);
    return true;
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    return await _exportChannel.invokeMethod<bool>('save', {
          'name': format.fileName,
          'mime': format.mime,
          'bytes': bytes,
        }) ??
        false;
  }
  final location = await getSaveLocation(
    suggestedName: format.fileName,
    acceptedTypeGroups: [
      XTypeGroup(label: format.label, extensions: [format.extension])
    ],
  );
  if (location == null) return false;
  await file.saveTo(location.path);
  return true;
}
