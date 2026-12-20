import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/recovery_main.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/recovery_import_service.dart';

const _date = '2026-01-01';
const _validationSummary =
    'Validated: tasks: 1, journals: 0, rewards: 0, productivity: 0, '
    'instructions: 0, settings: 0';
const _success = 'Imported into recovery app. Verify against original.';
const _refreshWarning =
    'Import saved. Restart Momentum to refresh productivity totals.';

String _reviewedBundle({bool includeArchived = false}) => jsonEncode({
      'schema': 1,
      'source': 'com.example.momentum',
      'sections': {
        for (final name in RecoveryImportService.sections) name: [],
        if (includeArchived)
          'rewards': [
            {
              'id': 'reward-1',
              'reviewed': true,
              'evidence': ['capture-2'],
              'amount': 12.5,
            },
          ],
        'tasks': [
          {
            'id': 'task-1',
            'reviewed': true,
            'evidence': ['capture-1'],
            'date': _date,
            'task': 'Recovered task',
            'description': '',
            'category': 'Personal',
            'priority': 'Medium',
            'status': 'Completed',
            'done': true,
            'repeatTask': false,
            'urgent': false,
            'important': false,
            'estimatedMinutes': 10,
            'routineEnabled': true,
            'colorValue': 4280191205,
          },
        ],
      },
    });

void main() {
  late Directory directory;
  late Box<List> box;
  final importButton = find.widgetWithText(FilledButton, 'Import');
  final validateButton = find.widgetWithText(OutlinedButton, 'Validate');
  final confirmButton = find.widgetWithText(TextButton, 'Import');

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('momentum_recovery_ui_');
    Hive.init(directory.path);
    await HiveService.instance.init();
    box = Hive.box<List>('tasksBox');
    await box.put(_date, [
      Task(
          id: 'existing', task: 'Existing task', dueDate: DateTime(2026, 1, 1)),
    ]);
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> confirmImport(WidgetTester tester, String message) async {
    await tester.runAsync(() => tester.tap(confirmButton));
    final status = find.text(message);
    final elapsed = Stopwatch()..start();
    while (status.evaluate().isEmpty &&
        elapsed.elapsed < const Duration(seconds: 5)) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(status, findsOneWidget);
    await tester.pumpAndSettle();
  }

  List<String> storedIds() =>
      box.get(_date)!.whereType<Task>().map((task) => task.id).toList();

  testWidgets(
      'reviewing, cancelling and retrying import preserves existing data',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: RecoveryScreen()));
    final field = find.byType(TextField);
    await tester.enterText(field, '{invalid-json');
    await tester.tap(validateButton);
    await tester.pump();
    expect(find.textContaining('Validation failed:'), findsOneWidget);
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    expect(find.textContaining('Import failed:'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    await tester.enterText(field, _reviewedBundle());
    await tester.tap(validateButton);
    await tester.pump();
    expect(find.text(_validationSummary), findsOneWidget);
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    expect(find.text('Import into recovery app only?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(storedIds(), ['existing']);
    expect(box.containsKey(RecoveryImportService.archiveKey), isFalse);

    await tester.runAsync(() => tester.tap(importButton));
    await tester.pumpAndSettle();
    await confirmImport(tester, _success);
    expect(storedIds(), ['existing', 'recovery:task-1']);
    final archive = box.get(RecoveryImportService.archiveKey);
    expect(archive, hasLength(1));
    expect(HiveService.instance.getLifetimeProductivityStats().totalPoints,
        greaterThan(0));

    await tester.tap(importButton);
    await tester.pumpAndSettle();
    expect(find.textContaining('This bundle was already imported.'),
        findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(storedIds(), ['existing', 'recovery:task-1']);
    expect(box.get(RecoveryImportService.archiveKey), archive);
  });

  testWidgets('a productivity refresh failure reports the completed import',
      (tester) async {
    await tester.runAsync(() =>
        box.put(HiveService.dirtyProductivityKey('invalid-date'), const []));
    await tester.pumpWidget(const MaterialApp(home: RecoveryScreen()));
    await tester.enterText(find.byType(TextField), _reviewedBundle());
    await tester.runAsync(() => tester.tap(importButton));
    await tester.pumpAndSettle();
    await confirmImport(tester, _refreshWarning);

    expect(storedIds(), ['existing', 'recovery:task-1']);
    expect(box.containsKey(RecoveryImportService.archiveKey), isTrue);
    expect(box.containsKey(HiveService.dirtyProductivityKey(_date)), isTrue);
    expect(tester.widget<FilledButton>(importButton).onPressed, isNotNull);
  });

  testWidgets('archived records can be read after reopening the recovery app',
      (tester) async {
    await tester.runAsync(() async {
      await RecoveryImportService(box)
          .importReviewed(_reviewedBundle(includeArchived: true));
      await Hive.close();
      await HiveService.instance.init();
      box = Hive.box<List>('tasksBox');
    });
    final archive = List.of(box.get(RecoveryImportService.archiveKey)!);
    await tester.pumpWidget(const MaterialApp(home: RecoveryScreen()));
    await tester.tap(find.text('View recovery archive'));
    await tester.pumpAndSettle();
    expect(find.text('Recovery archive'), findsOneWidget);
    expect(find.text('Tasks'), findsNothing);
    await tester.tap(find.text('Rewards'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('reward-1'));
    await tester.pumpAndSettle();
    final text = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(text.data, contains('"amount": 12.5'));
    expect(text.data, contains('"capture-2"'));
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Momentum Recovery'), findsOneWidget);
    expect(box.get(RecoveryImportService.archiveKey), archive);
    expect(storedIds(), ['existing', 'recovery:task-1']);
  });

  testWidgets('an unreadable archive stays stored and shows recovery guidance',
      (tester) async {
    await tester.runAsync(
        () => box.put(RecoveryImportService.archiveKey, ['invalid archive']));
    await tester.pumpWidget(const MaterialApp(home: RecoveryScreen()));
    await tester.tap(find.text('View recovery archive'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Keep your original reviewed JSON'),
        findsOneWidget);
    expect(box.get(RecoveryImportService.archiveKey), ['invalid archive']);
  });
}
