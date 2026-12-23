import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/dashboard_focus_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late HiveService store;
  const timerKey = '__meta_dashboard_focus__';
  bool active() => true;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('dashboard_focus_');
    Hive.init(directory.path);
    store = HiveService.forTesting(
      boxName: 'focus',
      cloudSyncAvailable: false,
      apiBaseUrl: 'https://example.invalid',
      webSocketUrl: 'wss://example.invalid/ws',
    );
    await store.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('summary uses Progress aggregates and only a display first name',
      () async {
    expect(store.localWebSummary()['firstName'], isEmpty);
    await store.setUsername('Rohan Private');
    final now = DateTime.now();
    await store.addTask(
        now,
        Task(
          task: 'Private title',
          dueDate: now,
          estimatedMinutes: 30,
          important: true,
          done: true,
        ));
    final stats = store.getLifetimeProductivityStats();
    final summary = store.localWebSummary();
    expect(stats.xp, isPositive);
    expect(summary['xp'], stats.xp);
    expect(summary['streak'], stats.currentStreak);
    expect(summary['focusMinutes'], (stats.totalFocusHours * 60).round());
    expect(summary['firstName'], 'Rohan');
    expect(jsonEncode(summary), isNot(contains('Private')));
    await store.setUsername('name@example.org');
    expect(store.localWebSummary()['firstName'], isEmpty);
  });

  test('both timer controls use the same persisted revision and local guards',
      () async {
    expect(store.localWebSummary()['timer'], {
      'duration': 1500,
      'remaining': 1500,
      'running': false,
      'revision': 0,
    });
    await store.localWebTimer('reset', 0, 300, active);
    await store.localWebTimer('start', 1, null, active);
    expect(store.dashboardFocus.running, isTrue);
    expect(store.dashboardFocus.remaining, inInclusiveRange(295, 300));
    await expectLater(
        store.localWebTimer('reset', 1, 3000, active), throwsStateError);
    await expectLater(
        store.localWebTimer('pause', 2, null, () => false), throwsStateError);
    expect(store.dashboardFocus.running, isTrue);
    await store.localWebTimer('pause', 2, null, active);
    final paused = store.dashboardFocus.toJson();
    await Hive.close();
    await store.init();
    expect(store.localWebSummary()['timer'], paused);
    expect(store.dashboardFocus.running, isFalse);
    await expectLater(
        store.localWebTimer('reset', 3, 99, active), throwsStateError);
    await expectLater(
        store.localWebTimer('start', 3, 300, active), throwsStateError);
    await expectLater(
        store.localWebTimer('invalid', 3, null, active), throwsStateError);
    expect(store.dashboardFocus.duration, 300);
    await Hive.box<List>(store.boxName)
        .put('__meta_cloud_account__', ['linked']);
    expect(store.localWebSummary, throwsStateError);
    await expectLater(
        store.localWebTimer('start', 3, null, active), throwsStateError);
  });

  test(
      'expired session can restart without awarding task credit or changing data on read',
      () async {
    final box = Hive.box<List>(store.boxName);
    final expired = [300, 300000, DateTime.now().millisecondsSinceEpoch - 1, 7];
    await box.put(timerKey, expired);
    expect(store.dashboardFocus.toJson(), {
      'duration': 300,
      'remaining': 0,
      'running': false,
      'revision': 8,
    });
    expect(store.localWebSummary()['xp'], 0);
    expect(box.get(timerKey), expired);
    await expectLater(
        store.localWebTimer('pause', 7, null, active), throwsStateError);
    await store.localWebTimer('start', 8, null, active);
    expect(store.dashboardFocus.running, isTrue);
    expect(store.dashboardFocus.remaining, inInclusiveRange(295, 300));
    expect(store.dashboardFocus.revision, 9);
  });

  testWidgets('mobile card follows web commands and can update the same timer',
      (tester) async {
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: DashboardFocusCard(store: store))));
    expect(find.text('25:00'), findsOneWidget);
    await tester.runAsync(() async {
      await store.localWebTimer('reset', 0, 300, active);
      await store.localWebTimer('start', 1, null, active);
    });
    await tester.pump();
    expect(find.text('Pause'), findsOneWidget);
    await tester.runAsync(() async {
      final changed = Hive.box<List>(store.boxName).watch(key: timerKey).first;
      await tester.tap(find.text('Pause'));
      await changed.timeout(const Duration(seconds: 3));
    });
    await tester.pump();
    expect(store.localWebSummary()['timer']['running'], isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
