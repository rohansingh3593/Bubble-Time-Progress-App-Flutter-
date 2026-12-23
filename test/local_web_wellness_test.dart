import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/screens/daily_trackers_view.dart';
import 'package:momentum/screens/home_views.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/utils/calendar_dates.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late HiveService store;
  final day = DateTime(2026, 12, 31);
  bool active() => true;

  HiveService service() => HiveService.forTesting(
        boxName: 'local_wellness',
        cloudSyncAvailable: false,
        apiBaseUrl: '',
        webSocketUrl: '',
      );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('momentum_trackers_');
    Hive.init(directory.path);
    store = service();
    await store.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('shared fields persist by date without reading or changing Journal',
      () async {
    await store.saveJournalEntry(JournalEntry(
      date: day,
      mood: 'Happy',
      reflection: 'Private reflection',
      completedTasks: 0,
      totalTasks: 0,
      productivityScore: 0,
    ));
    const empty = {'water': 0, 'mood': null, 'energy': 0, 'note': ''};
    const values = {
      'water': 8,
      'mood': 0,
      'energy': 5,
      'note': 'One\nदो ✨',
    };
    expect(store.localWebWellness(day), empty);
    await Future.wait([
      for (final field in values.keys)
        store.localWebUpdateWellness(
            day, field, values[field], empty[field], active),
    ]);
    await Hive.close();
    store = service();
    await store.init();
    final selected = store.localWebWeek(day)['days'][day.weekday - 1];
    expect(selected['wellness'], values);
    expect(selected['tasks'], isEmpty);
    expect(store.localWebWellness(addCalendarDays(day, 1)), empty);
    expect(store.getJournalEntryForDate(day)?.reflection, 'Private reflection');
    expect(store.getJournalEntryForDate(day)?.mood, 'Happy');
    expect(store.localWebAllowed, isTrue);
    await store.localWebUpdateWellness(day, 'mood', null, 0, active);
    expect(store.localWebWellness(day)['mood'], isNull);
  });

  test('stale writes fail after waiting in the queue, unrelated fields merge',
      () async {
    final first =
        store.localWebUpdateWellness(day, 'note', 'Latest', '', active);
    final stale =
        store.localWebUpdateWellness(day, 'note', 'Older', '', active);
    final water = store.localWebUpdateWellness(day, 'water', 5, 0, active);
    await expectLater(stale, throwsStateError);
    await Future.wait([first, water]);
    expect(store.localWebWellness(day)['note'], 'Latest');
    expect(store.localWebWellness(day)['water'], 5);
  });

  test('enforces bounds, session and local-only access before writing',
      () async {
    for (final entry in <(String, Object?, Object?)>[
      ('water', 9, 0),
      ('water', -1, 0),
      ('water', '2', 0),
      ('mood', 5, null),
      ('mood', -1, null),
      ('energy', 6, 0),
      ('energy', 1, 0.0),
      ('note', 'x' * 1801, ''),
      ('note', null, ''),
      ('reflection', 'private', null),
    ]) {
      await expectLater(
          store.localWebUpdateWellness(
            day,
            entry.$1,
            entry.$2,
            entry.$3,
            active,
          ),
          throwsStateError);
    }
    await expectLater(
      store.localWebUpdateWellness(day, 'water', 3, 0, () => false),
      throwsStateError,
    );
    expect(store.localWebWellness(day)['water'], 0);
    final box = Hive.box<List>(store.boxName);
    await box.put('__meta_cloud_account__', ['locked']);
    expect(() => store.localWebWellness(day), throwsStateError);
    await expectLater(
      store.localWebUpdateWellness(day, 'note', 'leak', '', active),
      throwsStateError,
    );
    await box.delete('__meta_cloud_account__');
    expect(store.localWebWellness(day)['note'], '');
  });

  testWidgets(
      'phone edits without a server refresh the week and browser edits update an open screen',
      (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: MoreView(service: store)));
    await tester.enterText(find.byType(TextField), 'daily trackers');
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Daily trackers'));
    expect(find.text('0 of 8 glasses'), findsOneWidget);
    await tapAndWaitForHive(
      tester,
      find.byTooltip('Add a glass'),
      () => store.localWebWellness(today)['water'] == 1,
      expected: 'the glass was recorded',
    );
    expect(
        store.localWebWeek(today)['days'][today.weekday - 1]['wellness']
            ['water'],
        1);
    await tester.runAsync(
        () => store.localWebUpdateWellness(today, 'water', 4, 1, active));
    await tester.pumpAndSettle();
    expect(find.text('4 of 8 glasses'), findsOneWidget);
    await tapVisible(tester, find.text('Daily note'));
    await tester.enterText(find.byType(TextField), 'Note from phone');
    await tapAndWaitForHive(tester, find.text('Save note'),
        () => store.localWebWellness(today)['note'] == 'Note from phone',
        expected: 'the note was recorded');
    await tester.pumpAndSettle();
    expect(find.text('Note from phone'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a pending phone draft does not overwrite a laptop note',
      (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    await tester.pumpWidget(MaterialApp(home: DailyTrackersView(store: store)));
    await tapVisible(tester, find.text('Daily note'));
    await tester.enterText(find.byType(TextField), 'Unsaved draft');
    await tester.runAsync(() =>
        store.localWebUpdateWellness(today, 'note', 'From laptop', '', active));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('Save note')));
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(find.byType(TextField)).decoration?.errorText,
        contains('The note changed elsewhere'));
    expect(find.text('Unsaved draft'), findsOneWidget);
    expect(store.localWebWellness(today)['note'], 'From laptop');
    await tapVisible(tester, find.text('Load saved note'));
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text,
        'From laptop');
  });
}
