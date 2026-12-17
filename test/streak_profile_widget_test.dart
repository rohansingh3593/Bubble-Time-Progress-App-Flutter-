import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/journey_entry.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/screens/journal_view.dart';
import 'package:momentum/screens/journey_timeline_view.dart';
import 'package:momentum/screens/streak_view.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/profile_avatar.dart';

import 'support/hive_widget_interaction.dart';

class _ProfileStorage extends HiveService {
  _ProfileStorage()
      : super.forTesting(boxName: 'profile', apiBaseUrl: '', webSocketUrl: '');

  Future<void>? usernameWrite;

  @override
  Future<void> setUsername(String username) {
    final write = super.setUsername(username);
    usernameWrite = write;
    return write;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _ProfileStorage storage;
  late DateTime today;
  const reflection = 'Finished the handover with the support team.';
  const milestone = 'Released the handover notes';

  setUp(() async {
    today = DateUtils.dateOnly(DateTime.now());
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    directory = await Directory.systemTemp.createTemp('streak_profile_');
    Hive.init(directory.path);
    storage = _ProfileStorage();
    await storage.init();
    await storage.saveUserProfile(storage.getUserProfile().copyWith(
          fullName: 'Mina Rivers',
          avatarBorderStyle: 'Golden Frame',
        ));
    await storage.addTask(
        yesterday,
        Task(
          task: 'Draft the handover',
          dueDate: yesterday,
          done: true,
          status: 'Completed',
          estimatedMinutes: 30,
        ));
    await storage.addTask(
        today,
        Task(
          task: 'Send the handover',
          dueDate: today,
          done: true,
          important: true,
          status: 'Completed',
          estimatedMinutes: 45,
        ));
    await storage.addTask(
        today,
        Task(
          task: 'Obsolete planning meeting',
          dueDate: today,
          status: 'Cancelled',
        ));
    await storage.saveJournalEntry(JournalEntry(
      date: today,
      mood: 'Happy',
      reflection: reflection,
      completedTasks: 1,
      totalTasks: 1,
      productivityScore: 100,
    ));
    await storage.saveJourneyEntry(JourneyEntry(
      id: 'handover-notes',
      date: today,
      type: 'Milestone',
      title: milestone,
      description: 'Everyone acknowledged the handover.',
      relatedTaskName: 'Send the handover',
      colorValue: 0xFF1E88E5,
    ));
  });

  tearDown(() async {
    await binding.runAsync(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
  });

  testWidgets('streak profile shows persisted progress and opens its routes',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(340, 1200);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester
        .pumpWidget(MaterialApp(home: StreakView(hiveService: storage)));
    await tester.pumpAndSettle();

    final profile =
        find.widgetWithText(ExpansionTile, 'Profile and milestones');
    Finder within(Finder finder) =>
        find.descendant(of: profile, matching: finder);
    Finder metric(String label) => find
        .ancestor(of: within(find.text(label)), matching: find.byType(Column))
        .first;
    void expectMetric(String label, String value) => expect(
        find.descendant(of: metric(label), matching: find.text(value)),
        findsOneWidget);

    await tapVisible(tester, find.text('Profile and milestones'));
    expect(within(find.text('Mina Rivers')), findsOneWidget);
    expect(within(find.text('MR')), findsOneWidget);
    expect(within(find.text('Rank Getting started')), findsOneWidget);
    // Today's reflection completes an important Journal task. Yesterday's
    // missing reflection keeps yesterday active without extending the streak.
    expect(within(find.textContaining('1 day streak')), findsOneWidget);
    expectMetric('Completed', '3');
    expectMetric('Important', '2');
    expectMetric('Active days', '2');
    expectMetric('Journal', '1');
    expectMetric('Score', '75%');

    final edit = within(find.byTooltip('Edit username'));
    Future<void> openEditor() async {
      await tester.ensureVisible(edit);
      await tester.pump();
      await tester.runAsync(() => tester.tap(edit));
      await tester.pumpAndSettle();
    }

    await openEditor();
    final field = find.widgetWithText(TextFormField, 'Username');
    expect(tester.widget<TextFormField>(field).initialValue, 'Mina Rivers');
    await tester.enterText(field, 'Discarded name');
    await tapVisible(tester, find.text('Cancel'));
    expect(storage.getUsername(), 'Mina Rivers');
    expect(storage.usernameWrite, isNull);

    await openEditor();
    await tester.enterText(field, '  Mina Park  ');
    await tapAndWaitForHive(tester, find.widgetWithText(ElevatedButton, 'Save'),
        () => storage.usernameWrite != null,
        expected: 'Saving the profile starts its write');
    await tester.runAsync(() => storage.usernameWrite!);
    await tester.pumpAndSettle();
    expect(storage.getUsername(), 'Mina Park');
    expect(within(find.text('MP')), findsOneWidget);

    await tapVisible(tester, within(find.text('Open Journey Timeline')));
    expect(find.byType(JourneyTimelineView), findsOneWidget);
    final entry = find.text(milestone);
    if (entry.evaluate().isEmpty) {
      await tester.scrollUntilVisible(entry, 300,
          scrollable: find.byType(Scrollable).first);
    }
    expect(entry, findsOneWidget);
    expect(find.text('Everyone acknowledged the handover.'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tapVisible(tester, within(find.byType(ProfileAvatar)));
    expect(find.byType(JournalView), findsOneWidget);
    expect(find.text(reflection), findsOneWidget);
    expect(find.text('Entry saved'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
