import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/screens/journal_view.dart';
import 'package:momentum/services/hive_service.dart';

class _JournalStorage extends HiveService {
  _JournalStorage()
      : super.forTesting(
            boxName: 'journal_test', apiBaseUrl: '', webSocketUrl: '');

  bool blockDrafts = false;
  bool blockDraftClears = false;
  bool blockEntries = false;
  Future<void> Function(String text)? beforeDraftWrite;

  @override
  Future<void> saveJournalDraft(DateTime date, String text, String mood) async {
    if (blockDrafts) throw const FileSystemException('Draft store unavailable');
    await beforeDraftWrite?.call(text);
    await super.saveJournalDraft(date, text, mood);
  }

  @override
  Future<void> clearJournalDraft(DateTime date) async {
    if (blockDraftClears) {
      throw const FileSystemException('Draft cleanup unavailable');
    }
    await super.clearJournalDraft(date);
  }

  @override
  Future<void> saveJournalEntry(JournalEntry entry) async {
    if (blockEntries) {
      throw const FileSystemException('Entry store unavailable');
    }
    await super.saveJournalEntry(entry);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final date = DateTime(2026, 10, 28);
  late Directory directory;
  late _JournalStorage storage;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('journal_recovery_');
    Hive.init(directory.path);
    storage = _JournalStorage();
    await storage.init();
  });

  tearDown(() async {
    await binding.runAsync(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
  });

  Future<void> mount(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 1200);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: JournalView(hiveService: storage, initialDate: date),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> waitForText(WidgetTester tester, String message) async {
    final finder = find.text(message);
    final elapsed = Stopwatch()..start();
    while (finder.evaluate().isEmpty &&
        elapsed.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(finder, findsOneWidget);
  }

  testWidgets('journal keeps work after draft and entry failures and retries',
      (tester) async {
    final box = Hive.box<List>(storage.boxName);
    await tester.runAsync(() => box.put('2026-10-28', [
          Task(task: 'Done', dueDate: date, done: true, status: 'Completed'),
          Task(task: 'Planned', dueDate: date),
          Task(task: 'Cancelled', dueDate: date, status: 'Cancelled'),
        ]));
    await mount(tester);
    final field = find.byType(TextField);
    final save = find.text('Save reflection');
    await tester.tap(save);
    await tester.pump();
    expect(find.text('Write a reflection before saving.'), findsOneWidget);
    expect(find.text('Retry saving draft'), findsNothing);

    storage.blockDrafts = true;
    final initialDateLabel =
        MaterialLocalizations.of(tester.element(field)).formatFullDate(date);
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(ChoiceChip, 'Anxious'));
      await tester.enterText(field, '  Preserve these words.  ');
    });
    await waitForText(
        tester, 'Draft could not be saved. Keep this page open and retry.');
    await tester.runAsync(() => tester.tap(find.byTooltip('Next day')));
    await tester.pump();
    await waitForText(
        tester, 'Draft could not be saved. Keep this page open and retry.');
    expect(find.text(initialDateLabel), findsOneWidget);
    expect(find.text('  Preserve these words.  '), findsOneWidget);
    expect(storage.getJournalDraft(date), isNull);

    storage.blockDrafts = false;
    await tester.runAsync(() => tester.tap(find.text('Retry saving draft')));
    await waitForText(tester, 'Draft saved on this device');
    expect(storage.getJournalDraft(date), {
      'text': '  Preserve these words.  ',
      'mood': 'Anxious',
    });

    storage.blockEntries = true;
    await tester.runAsync(() => tester.tap(save));
    await waitForText(tester,
        'Could not save the entry. Your writing is still here; please retry.');
    expect(find.text('Retry saving draft'), findsNothing);
    expect(storage.getJournalEntryForDate(date), isNull);
    expect(storage.getJournalDraft(date)?['text'], '  Preserve these words.  ');

    storage.blockEntries = false;
    await tester.runAsync(() => tester.tap(save));
    await waitForText(tester, 'Journal entry saved');
    final entry = storage.getJournalEntryForDate(date)!;
    expect(entry.mood, 'Anxious');
    expect(entry.reflection, 'Preserve these words.');
    // The saved reflection completes the generated Daily Journal task.
    expect(entry.completedTasks, 2);
    expect(entry.totalTasks, 3);
    expect(entry.productivityScore, 67);
    expect(storage.getJournalDraft(date), isNull);
  });

  testWidgets(
      'journal opens a chosen date and preserves its draft on history navigation',
      (tester) async {
    final earlier = DateTime(date.year, date.month, date.day - 1);
    const archived = 'An earlier reflection.';
    await tester.runAsync(() => storage.saveJournalEntry(JournalEntry(
          date: earlier,
          mood: 'Happy',
          reflection: archived,
          completedTasks: 1,
          totalTasks: 1,
          productivityScore: 100,
        )));
    await mount(tester);

    final field = find.byType(TextField);
    await tester.tap(find.byTooltip('Choose journal date'));
    await tester.pumpAndSettle();
    expect(find.text('Choose journal date'), findsOneWidget);
    await tester.tap(find.descendant(
        of: find.byType(DatePickerDialog),
        matching: find.text('${earlier.day}')));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('OK')));
    await waitForText(tester, archived);
    await tester.pumpAndSettle();
    expect(storage.getJournalDraft(date), isNull);

    await tester.runAsync(() => tester.tap(find.byTooltip('Next day')));
    await waitForText(tester, 'New reflection');
    const draft = 'Still working on this day.';
    await tester.runAsync(() => tester.enterText(field, draft));
    await waitForText(tester, 'Draft saved on this device');
    await tester.tap(find.text('History and insights'));
    await tester.pumpAndSettle();
    final historyEntry = find.text(archived);
    await tester.ensureVisible(historyEntry);
    await tester.runAsync(() => tester.tap(historyEntry));
    final dateLabel =
        MaterialLocalizations.of(tester.element(field)).formatFullDate(earlier);
    await waitForText(tester, dateLabel);
    expect(tester.widget<TextField>(field).controller!.text, archived);
    expect(storage.getJournalDraft(date)?['text'], draft);
    expect(tester.takeException(), isNull);
  });

  testWidgets('entry success survives a failure to clear its saved draft',
      (tester) async {
    await mount(tester);
    const reflection = 'A saved entry with a draft copy.';
    await tester
        .runAsync(() => tester.enterText(find.byType(TextField), reflection));
    await waitForText(tester, 'Draft saved on this device');
    storage.blockDraftClears = true;
    await tester.runAsync(() => tester.tap(find.text('Save reflection')));
    await waitForText(tester, 'Retry draft cleanup');
    expect(find.text('Entry saved'), findsOneWidget);
    expect(storage.getJournalEntryForDate(date)?.reflection, reflection);
    expect(storage.getJournalDraft(date)?['text'], reflection);

    storage.blockDraftClears = false;
    await tester.runAsync(() => tester.tap(find.text('Retry draft cleanup')));
    await tester.pumpAndSettle();
    expect(find.text('Retry draft cleanup'), findsNothing);
    expect(storage.getJournalDraft(date), isNull);
    expect(storage.getJournalEntryForDate(date)?.reflection, reflection);
  });

  testWidgets('journal history and undo preserve the saved reflection',
      (tester) async {
    final latest = JournalEntry(
      date: date,
      mood: 'Happy',
      reflection: 'Submitted the final design.',
      completedTasks: 3,
      totalTasks: 3,
      productivityScore: 100,
    );
    final older = JournalEntry(
      date: date.subtract(const Duration(days: 1)),
      mood: 'Neutral',
      reflection: '',
      completedTasks: 3,
      totalTasks: 5,
      productivityScore: 60,
    );
    await tester.runAsync(() async {
      await storage.saveJournalEntry(latest);
      await storage.saveJournalEntry(older);
    });
    await mount(tester);
    await tester.tap(find.text('History and insights'));
    await tester.pumpAndSettle();
    expect(find.text('Reflection History'), findsOneWidget);
    expect(find.text('80%'), findsOneWidget);
    expect(find.text('No reflection text saved.'), findsOneWidget);
    expect(
        find.text(
            'Your reflections are trending with strong productivity days.'),
        findsOneWidget);

    final delete = find.text('Delete entry');
    await tester.ensureVisible(delete);
    await tester.runAsync(() => tester.tap(delete));
    await tester.pumpAndSettle();
    expect(find.text('Delete journal entry?'), findsOneWidget);
    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(storage.getJournalEntryForDate(date)?.reflection, latest.reflection);

    await tester.runAsync(() => tester.tap(delete));
    await tester.pumpAndSettle();
    await tester.runAsync(
        () => tester.tap(find.widgetWithText(FilledButton, 'Delete')));
    await waitForText(tester, 'journal entry deleted');
    await tester.pumpAndSettle();
    expect(storage.getJournalEntryForDate(date), isNull);
    expect(storage.getJournalEntryForDate(older.date), isNotNull);

    await tester.runAsync(() => tester.tap(find.text('Undo')));
    await waitForText(tester, 'Entry saved');
    final restored = storage.getJournalEntryForDate(date)!;
    expect(restored.reflection, latest.reflection);
    expect(restored.productivityScore, 100);
  });

  testWidgets('date change waits for the newest draft and keeps failed edits',
      (tester) async {
    final nextDate = DateTime(date.year, date.month, date.day + 1);
    await tester.runAsync(
        () => storage.saveJournalDraft(nextDate, 'Draft for next day', 'Good'));
    await mount(tester);
    final field = find.byType(TextField);
    final dateLabel =
        MaterialLocalizations.of(tester.element(field)).formatFullDate(date);
    final releaseFirstWrite = Completer<void>();
    storage.beforeDraftWrite = (text) async {
      if (text == 'First edit') await releaseFirstWrite.future;
      if (text == 'Latest edit') throw const FileSystemException('Disk full');
    };

    await tester.runAsync(() async {
      await tester.enterText(field, 'First edit');
      await tester.tap(find.byTooltip('Next day'));
      await tester.enterText(field, 'Latest edit');
      releaseFirstWrite.complete();
    });
    await waitForText(
        tester, 'Draft could not be saved. Keep this page open and retry.');
    expect(find.text(dateLabel), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, 'Latest edit');
    expect(storage.getJournalDraft(date)?['text'], 'First edit');
    expect(storage.getJournalDraft(nextDate)?['text'], 'Draft for next day');

    storage.beforeDraftWrite = null;
    await tester.runAsync(() => tester.tap(find.byTooltip('Next day')));
    await waitForText(tester, 'Draft for next day');
    expect(storage.getJournalDraft(date)?['text'], 'Latest edit');
    expect(storage.getAllJournalEntries(), isEmpty);
  });
}
