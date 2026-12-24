import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/main.dart';
import 'package:momentum/models/motivation_motto.dart';
import 'package:momentum/screens/motivation_motto_dashboard_view.dart';
import 'package:momentum/services/hive_service.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  testWidgets('quotes survive a failed save, editing, and a failed undo',
      (tester) async {
    final store = await _openStore(tester);
    await _mount(tester, store);
    expect(find.text('No saved quotes'), findsOneWidget);
    expect(find.text('No featured quote'), findsOneWidget);

    final add = find.byKey(const ValueKey('add-motivation-motto'));
    final save = find.widgetWithText(ElevatedButton, 'Save');
    final editor = find.byType(AlertDialog);
    await tapVisible(tester, add);
    await tapVisible(tester, save);
    expect(find.text('Enter a quote'), findsOneWidget);
    expect(store.getMotivationMottos(), isEmpty);
    await tester.enterText(_field('Title (Optional)'), '  focus note ');
    await tester.enterText(_field('Quote / Motto *'), '  One step at a time ');
    await tester.enterText(_field('Author / Source (Optional)'), '  workshop ');
    await tester.enterText(_field('Mood'), ' calm ');
    await tapVisible(tester, find.byType(DropdownButtonFormField<String>));
    await tapVisible(tester, find.text('Work').hitTestable().last);

    store.failNextSave = true;
    await tapAndWaitForHive(
      tester,
      save,
      () => tester.any(find.text('Could not save. Please retry.')),
      expected: 'Failed save keeps the quote editor open',
    );
    expect(store.getMotivationMottos(), isEmpty);
    expect(tester.widget<TextField>(_field('Quote / Motto *')).controller!.text,
        '  One step at a time ');
    await tapAndWaitForHive(
      tester,
      save,
      () => store.getMotivationMottos().length == 1 && !tester.any(editor),
      expected: 'Retried quote is saved',
    );
    expect(editor, findsNothing);
    final first = store.getMotivationMottos().single;
    expect(first.quote, 'One step at a time');
    expect(first.title, 'focus note');
    expect(first.author, 'workshop');
    expect(first.category, 'Work');
    expect(first.mood, 'Calm');
    expect(find.text('Focus Note'), findsOneWidget);
    expect(find.text('Workshop'), findsNWidgets(2));

    Finder card(String quote) =>
        find.ancestor(of: find.text(quote), matching: find.byType(Card));
    Finder action(String label, String quote) => find.descendant(
        of: card(quote), matching: find.widgetWithText(TextButton, label));
    Finder chip(String label) => find.widgetWithText(FilterChip, label);
    MotivationMotto savedFirst() => store
        .getMotivationMottos()
        .singleWhere((motto) => motto.id == first.id);

    for (final choice in <(String, bool Function(MotivationMotto))>[
      ('Favorite', (motto) => motto.favorite),
      ('Pinned', (motto) => motto.pinned),
      ('Today’s Motto', (motto) => motto.todaysMotto),
    ]) {
      await tapAndWaitForHive(
        tester,
        chip(choice.$1),
        () => choice.$2(savedFirst()),
        expected: '${choice.$1} choice is saved',
      );
      expect(tester.widget<FilterChip>(chip(choice.$1)).selected, isTrue);
    }

    await tapVisible(tester, add);
    await tester.enterText(_field('Quote / Motto *'), 'Begin again');
    await tapAndWaitForHive(
      tester,
      save,
      () => store.getMotivationMottos().length == 2 && !tester.any(editor),
      expected: 'A second quote is saved',
    );
    expect(store.getMotivationMottos().map((quote) => quote.quote),
        ['Begin again', first.quote]);
    expect(store.getFeaturedMotivationMotto()?.id, first.id);
    await tapAndWaitForHive(
      tester,
      action('Disable', first.quote),
      () =>
          !savedFirst().enabled &&
          tester
              .widgetList<TextButton>(action('Enable', first.quote))
              .any((button) => button.onPressed != null),
      expected: 'Disabled quote is no longer featured',
    );
    expect(store.getFeaturedMotivationMotto()?.quote, 'Begin again');
    expect(find.text(first.quote), findsOneWidget);
    await tapAndWaitForHive(
      tester,
      action('Enable', first.quote),
      () =>
          savedFirst().enabled &&
          tester
              .widgetList<TextButton>(action('Edit', first.quote))
              .any((button) => button.onPressed != null),
      expected: 'Re-enabled quote retains its ranking flags',
    );
    expect(store.getFeaturedMotivationMotto()?.id, first.id);

    await tapVisible(tester, action('Edit', first.quote));
    expect(find.text('Edit Motivation Motto'), findsOneWidget);
    expect(tester.widget<TextField>(_field('Quote / Motto *')).controller!.text,
        first.quote);
    const changed = 'Finish the next step';
    await tester.enterText(_field('Quote / Motto *'), changed);
    await tapAndWaitForHive(
      tester,
      save,
      () => savedFirst().quote == changed && !tester.any(editor),
      expected: 'Edit updates the same quote ID',
    );
    expect(store.getMotivationMottos(), hasLength(2));
    expect(savedFirst().todaysMotto, isTrue);
    expect(find.text(first.quote), findsNothing);

    await tapVisible(tester, action('Delete', changed));
    await tapVisible(tester, find.widgetWithText(TextButton, 'Keep'));
    expect(store.getMotivationMottos(), hasLength(2));
    await tapVisible(tester, action('Delete', changed));
    await tapAndWaitForHive(
      tester,
      find.widgetWithText(FilledButton, 'Delete'),
      () =>
          store.getMotivationMottos().length == 1 &&
          tester.any(find.text('quote deleted')),
      expected: 'Confirmed quote removal is persisted',
    );
    expect(find.text('quote deleted'), findsOneWidget);
    store.failNextSave = true;
    await tapAndWaitForHive(
      tester,
      find.text('Undo'),
      () => tester.any(find.text('Could not restore. Please retry.')),
      expected: 'Failed undo provides a retry action',
    );
    expect(store.getMotivationMottos().single.quote, 'Begin again');
    await tapAndWaitForHive(
      tester,
      find.text('Retry'),
      () => store.getMotivationMottos().length == 2,
      expected: 'Retry restores the original record and ranking flags',
    );
    await _restart(tester, store);
    expect(store.getFeaturedMotivationMotto()?.quote, changed);
    expect(savedFirst().author, 'workshop');
    expect(
        savedFirst().favorite &&
            savedFirst().pinned &&
            savedFirst().todaysMotto,
        isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('legacy reminder frequency falls back and changes survive reload',
      (tester) async {
    final store = await _openStore(tester);
    await tester.runAsync(() => store.saveMottoReminderSettings(
          const MottoReminderSettings(frequencyMinutes: 999, activeOnly: false),
        ));
    await _mount(tester, store);
    await tapVisible(tester, find.text('Reminder settings'));
    final dropdown = find.byType(DropdownButton<int>);
    final reminders = find.widgetWithText(SwitchListTile, 'Quote reminders');
    expect(find.byType(SwitchListTile), findsOneWidget);
    expect(
        find.text('Background notifications are unavailable.'), findsOneWidget);
    expect(tester.widget<DropdownButton<int>>(dropdown).value, 15);

    await tapAndWaitForHive(
      tester,
      reminders,
      () => store.getMottoReminderSettings().popupEnabled,
      expected: 'Reminders become enabled',
    );
    await tester.runAsync(() => store.reminderSettingsWrite!);
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<int>>(dropdown).onChanged, isNotNull);
    await tapVisible(tester, dropdown);
    expect(find.text('1 hour').hitTestable(), findsOneWidget);
    await tapAndWaitForHive(
      tester,
      find.text('2 hours').hitTestable().last,
      () => store.getMottoReminderSettings().frequencyMinutes == 120,
      expected: 'Two-hour reminder frequency is saved',
    );
    await tester.runAsync(() => store.reminderSettingsWrite!);
    await _restart(tester, store);
    await tapVisible(tester, find.text('Reminder settings'));
    expect(tester.widget<SwitchListTile>(reminders).value, isTrue);
    expect(store.getMottoReminderSettings().activeOnly, isFalse);
    expect(tester.widget<DropdownButton<int>>(dropdown).value, 120);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('failed reminder preference retains the selection for retry',
      (tester) async {
    final store = await _openStore(tester);
    await _mount(tester, store);
    await tapVisible(tester, find.text('Reminder settings'));
    final dropdown = find.byType(DropdownButtonFormField<int>);
    await tapVisible(tester, dropdown);
    store.failNextReminderSettings = true;
    await tapAndWaitForHive(
      tester,
      find.text('2 hours').hitTestable().last,
      () => store.reminderSettingsAttempts == 1,
      expected: 'The selected frequency was attempted once',
    );
    expect(store.getMottoReminderSettings().frequencyMinutes, 15);
    expect(
        tester
            .widget<DropdownButton<int>>(find.byType(DropdownButton<int>))
            .value,
        15);
    final retry = find.widgetWithText(TextButton, 'Retry');
    expect(retry, findsOneWidget);
    await tapAndWaitForHive(
      tester,
      retry,
      () =>
          store.getMottoReminderSettings().frequencyMinutes == 120 &&
          !tester.any(retry),
      expected: 'Retry persists the original selection',
    );
    expect(store.reminderSettingsAttempts, 2);
    await _restart(tester, store);
    expect(store.getMottoReminderSettings().frequencyMinutes, 120);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('legacy reminder settings apply only while the app is active',
      (tester) async {
    final store = await _openStore(tester);
    final quote =
        MotivationMotto.create(quote: 'Synthetic foreground reminder');
    await tester.runAsync(() async {
      await store.saveMotivationMotto(quote);
      await store.saveMottoReminderSettings(const MottoReminderSettings(
        popupEnabled: true,
        frequencyMinutes: 999,
        activeOnly: false,
      ));
    });

    final reminder = find.textContaining('Daily Motivation');
    final retry = find.widgetWithText(TextButton, 'Retry');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpWidget(MaterialApp(home: MainScreen(hiveService: store)));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(hours: 3));
    expect(reminder, findsNothing);
    expect(store.reminderHistoryAttempts, isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(minutes: 10));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(hours: 3));
    expect(reminder, findsNothing);
    expect(store.reminderHistoryAttempts, isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(minutes: 14));
    expect(reminder, findsNothing);
    store.failNextReminderHistory = true;
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(reminder, findsOneWidget);
    expect(retry, findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(hours: 1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(hours: 1));
    expect(reminder, findsOneWidget);
    expect(retry, findsOneWidget);
    expect(store.reminderHistoryAttempts, [quote.id]);

    await tapAndWaitForHive(
      tester,
      retry,
      () => store.getMotivationMottos().single.showCount == 1,
      expected: 'The same visible reminder history can be retried after resume',
    );
    await tester.runAsync(() => store.reminderHistoryWrite!);
    await tester.pump();
    await tapVisible(tester, find.widgetWithText(TextButton, 'Close'));
    expect(reminder, findsNothing);
    expect(store.reminderHistoryAttempts, [quote.id, quote.id]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('changing reminder settings cancels the previous schedule',
      (tester) async {
    final store = await _openStore(tester);
    final quote = MotivationMotto.create(quote: 'Synthetic reminder schedule');
    await tester.runAsync(() async {
      await store.saveMotivationMotto(quote);
      await store.saveMottoReminderSettings(
        const MottoReminderSettings(popupEnabled: true),
      );
    });

    final reminder = find.textContaining('Daily Motivation');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MaterialApp(home: MainScreen(hiveService: store)));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 8));
    await tester.runAsync(() => store.saveMottoReminderSettings(
          const MottoReminderSettings(popupEnabled: true, frequencyMinutes: 30),
        ));
    await tester.pump(const Duration(minutes: 15));
    expect(reminder, findsNothing);

    await tester.runAsync(() => store.saveMottoReminderSettings(
          const MottoReminderSettings(frequencyMinutes: 30),
        ));
    await tester.pump(const Duration(hours: 1));
    expect(reminder, findsNothing);
    expect(store.reminderHistoryAttempts, isEmpty);

    await tester.runAsync(() async {
      await store.setMotivationMottoFlag(quote.id, enabled: false);
      await store.saveMottoReminderSettings(
        const MottoReminderSettings(popupEnabled: true, frequencyMinutes: 30),
      );
    });
    await tester.pump(const Duration(hours: 1));
    expect(reminder, findsNothing);
    await tester
        .runAsync(() => store.setMotivationMottoFlag(quote.id, enabled: true));
    await tester.pump(const Duration(minutes: 29));
    expect(reminder, findsNothing);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(reminder, findsOneWidget);
    await tester.runAsync(() => store.reminderHistoryWrite!);
    expect(store.reminderHistoryAttempts, [quote.id]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'failed reminder history retries once and later alerts still open',
      (tester) async {
    final store = await _openStore(tester);
    final first = MotivationMotto(
      id: 'motto_test_first',
      quote: 'Synthetic first',
      createdAt: DateTime.utc(2026, 1, 1),
    );
    final second = MotivationMotto(
      id: 'motto_test_second',
      quote: 'Synthetic second',
      createdAt: DateTime.utc(2026, 1, 2),
    );
    await tester.runAsync(() async {
      await store.saveMotivationMotto(first);
      await store.saveMotivationMotto(second);
      await store.saveMottoReminderSettings(
        const MottoReminderSettings(popupEnabled: true),
      );
      await Hive.box<List>(store.boxName).close();
      await store.init();
    });
    final initial = store.getNextMotivationMotto()!;
    final next = store.getNextMotivationMotto(excludeId: initial.id)!;
    int count(String id) => store
        .getMotivationMottos()
        .singleWhere((motto) => motto.id == id)
        .showCount;
    store.failNextReminderHistory = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MaterialApp(home: MainScreen(hiveService: store)));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 15));
    await tester.pumpAndSettle();

    final heading = find.textContaining('Daily Motivation');
    final retry = find.widgetWithText(TextButton, 'Retry');
    final nextQuote = find.widgetWithText(TextButton, 'Next Quote');
    expect(heading, findsOneWidget);
    expect(retry, findsOneWidget);
    expect(count(initial.id), 0);
    await tapAndWaitForHive(
      tester,
      retry,
      () =>
          count(initial.id) == 1 &&
          tester
              .widgetList<TextButton>(nextQuote)
              .any((button) => button.onPressed != null),
      expected: 'Retry records one appearance and enables Next Quote',
    );
    expect(retry, findsNothing);
    expect(store.reminderHistoryAttempts, [initial.id, initial.id]);

    store.failNextReminderHistory = true;
    await tapVisible(tester, nextQuote);
    expect(retry, findsOneWidget);
    expect(find.text(initial.quote), findsWidgets);
    expect(count(next.id), 0);
    await tapVisible(tester, find.widgetWithText(TextButton, 'Close'));
    expect(heading, findsNothing);
    await tester.pump(const Duration(minutes: 15));
    await tester.pumpAndSettle();
    expect(heading, findsOneWidget);
    expect(store.reminderHistoryAttempts,
        [initial.id, initial.id, next.id, next.id]);
    await tester.runAsync(() => store.reminderHistoryWrite!);
    await tester.pumpAndSettle();
    expect(count(next.id), 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

Finder _field(String label) => find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.labelText == label,
    );

Future<_MottoStore> _openStore(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(530, 1050);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final store = (await tester.runAsync(() async => _MottoStore()))!;
  final directory = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('momentum-motto-'),
  ))!;
  addTearDown(() async {
    await tester.runAsync(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
  });
  await tester.runAsync(() async {
    Hive.init(directory.path);
    await store.init();
  });
  return store;
}

Future<void> _mount(WidgetTester tester, HiveService store) async {
  await tester.pumpWidget(
      MaterialApp(home: MotivationMottoDashboardView(hiveService: store)));
  await tester.pumpAndSettle();
}

Future<void> _restart(WidgetTester tester, HiveService store) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(() async {
    await Hive.box<List>(store.boxName).close();
    await store.init();
  });
  await _mount(tester, store);
}

class _MottoStore extends HiveService {
  _MottoStore()
      : super.forTesting(
            boxName: 'motto_widget_qa', apiBaseUrl: '', webSocketUrl: '');

  bool failNextSave = false;
  bool failNextReminderSettings = false;
  bool failNextReminderHistory = false;
  int reminderSettingsAttempts = 0;
  final reminderHistoryAttempts = <String>[];
  final _ioZone = Zone.current;
  Future<void>? reminderSettingsWrite;
  Future<void>? reminderHistoryWrite;

  @override
  Future<void> flush() => _ioZone.run(super.flush);

  @override
  Future<void> saveMottoReminderSettings(MottoReminderSettings settings) async {
    reminderSettingsAttempts++;
    if (failNextReminderSettings) {
      failNextReminderSettings = false;
      throw const FileSystemException(
          'Fixture reminder preference write failed');
    }
    await (reminderSettingsWrite =
        _ioZone.run(() => super.saveMottoReminderSettings(settings)));
  }

  @override
  Future<void> markMotivationMottoShown(String id) async {
    reminderHistoryAttempts.add(id);
    if (failNextReminderHistory) {
      failNextReminderHistory = false;
      throw const FileSystemException('Fixture reminder history write failed');
    }
    await (reminderHistoryWrite =
        _ioZone.run(() => super.markMotivationMottoShown(id)));
  }

  @override
  Future<void> saveMotivationMotto(MotivationMotto motto) async {
    if (failNextSave) {
      failNextSave = false;
      throw const FileSystemException('Fixture quote write failed');
    }
    await super.saveMotivationMotto(motto);
  }
}
