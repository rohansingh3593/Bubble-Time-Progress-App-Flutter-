import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/task_checklist_export.dart';

void main() {
  final task = Task(
    id: 'task-fixture',
    task: 'Review café release',
    description: 'Review notes, then "ship".\nKeep the source draft.',
    dueDate: DateTime(2026, 12, 21),
    priority: 'High',
    category: 'Work',
    estimatedMinutes: 30,
    steps: [
      TaskStep(id: 'parent', name: 'Verify documents'),
      TaskStep(id: 'sibling', name: 'Notify QA', status: 'Cancelled'),
      TaskStep(
        id: 'child',
        parentId: 'parent',
        name: '=release',
        description: 'Open the [signed] draft',
        status: 'Completed',
        minutes: 8,
        actualMinutes: 7,
        completedAt: DateTime(2026, 12, 21, 9),
      ),
      TaskStep(id: 'grandchild', parentId: 'child', name: 'Review attachment'),
    ],
  );

  test('Markdown preserves ordered nesting, status, notes and estimates', () {
    final text = exportTaskChecklist(task, ChecklistExportFormat.markdown);
    final checklist =
        text.split('\n').where((line) => line.trimLeft().startsWith('- ['));
    expect(checklist, [
      '- [ ] Review café release',
      '    - [ ] Verify documents',
      '        - [x] =release',
      '            - [ ] Review attachment',
      '    - [ ] Notify QA',
    ]);
    expect(
        text,
        contains(
            'Date 2026-12-21 · Category Work · Priority High · 30 min planned'));
    expect(text, contains('Completed · 8 min planned · 7 min recorded'));
    expect(text, contains(r'Open the \[signed\] draft'));
    expect(text, contains('Cancelled'));
  });

  test('Todoist template keeps hierarchy and encodes completion in description',
      () {
    final csv = exportTaskChecklist(task, ChecklistExportFormat.todoist);
    expect(
        csv,
        startsWith('TYPE,CONTENT,DESCRIPTION,PRIORITY,INDENT,AUTHOR,'
            'RESPONSIBLE,DATE,DATE_LANG,TIMEZONE,DURATION,DURATION_UNIT,DEADLINE,DEADLINE_LANG\r\n'));
    expect(
        csv,
        contains('task,Review café release,"Review notes, then ""ship"".\n'
            'Keep the source draft.\nMomentum status: Not Started\n'
            'Momentum category: Work\nMomentum priority: High",1,1,,,2026-12-21,en,,30,minute,,\r\n'));
    expect(
        csv,
        contains("task,'=release,\"Open the [signed] draft\n"
            'Momentum status: Completed\nRecorded minutes: 7\n'
            'Completed at: 2026-12-21T09:00:00.000",4,3,,,,,,8,minute,,\r\n'));
    expect(csv,
        contains('task,Review attachment,Momentum status: Not Started,4,4,'));
    expect(
        csv.indexOf('Review attachment'), lessThan(csv.indexOf('Notify QA')));
  });

  test(
      'Notion CSV stores parent IDs, position, depth and completion explicitly',
      () {
    final csv = exportTaskChecklist(task, ChecklistExportFormat.notion);
    expect(
        csv,
        startsWith(
            'Name,ID,Parent ID,Position,Depth,Status,Completed,Description,'));
    expect(csv,
        contains('Review café release,task-fixture,,1,0,Not Started,false,'));
    expect(
        csv,
        contains(
            "'=release,child,parent,3,2,Completed,true,Open the [signed] draft,8,7,"));
    expect(csv,
        contains('Review attachment,grandchild,child,4,3,Not Started,false,'));
    expect(
        csv, contains('Notify QA,sibling,task-fixture,5,1,Cancelled,false,'));
  });

  test('legacy descriptions export as a single checklist with stable step IDs',
      () {
    final legacy = Task(
      id: 'legacy',
      task: 'Legacy task',
      dueDate: DateTime(2026, 12, 21),
      done: true,
      description:
          'Legacy notes\n---PHASES---\nLegacy step | Details | Completed | 15',
    );
    final text = exportTaskChecklist(legacy, ChecklistExportFormat.markdown);
    expect(text, startsWith('- [x] Legacy task'));
    expect(text, contains('    - [x] Legacy step\n'));
    expect(text, isNot(contains('---PHASES---')));
    final csv = exportTaskChecklist(legacy, ChecklistExportFormat.notion);
    expect(
        csv,
        contains(
            'Legacy step,legacy:step:1,legacy,2,1,Completed,true,Details,15'));
    expect(legacy.steps, isNull);
  });

  testWidgets(
      'Android hands UTF-8 bytes to the local picker and reports cancel',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('momentum/checklist_export');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'save');
      final args = call.arguments as Map;
      expect(args['name'], 'momentum-checklist-notion.csv');
      expect(args['mime'], 'text/csv');
      expect(utf8.decode(args['bytes'] as Uint8List), 'Name\ncafé');
      return false;
    });
    expect(await saveChecklistFile(ChecklistExportFormat.notion, 'Name\ncafé'),
        isFalse);
  });
}
