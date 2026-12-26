import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/journey_entry.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/screens/journey_timeline_view.dart';
import 'package:momentum/services/hive_service.dart';

void main() {
  final storage = HiveService.instance;

  testWidgets('Journey orders saved days and retains activity and photo links',
      (tester) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final older = DateTime(today.year, today.month, today.day - 12);
    const attachment = 'attachments/field-notes.png';
    const remoteReference = 'https://example.invalid/progress.png';
    const reflection = 'I caught the release issue during review.';
    final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('journey_history_test_'));
    addTearDown(() async {
      await Hive.close();
      await directory!.delete(recursive: true);
    });
    await tester.runAsync(() async {
      Hive.init(directory!.path);
      await storage.init();
      await storage.addTask(
          today,
          Task(
            id: 'finished-export',
            task: 'Finish Export',
            dueDate: today,
            done: true,
            status: 'Completed',
            estimatedMinutes: 25,
          ));
      await storage.addTask(
          today,
          Task(
            id: 'missed-walk',
            task: 'Afternoon Walk',
            dueDate: today,
            repeatTask: true,
            repeatFrequency: 'Daily',
            status: 'Missed',
          ));
      await storage.addTask(
          today,
          Task(
            id: 'pending-report',
            task: 'Unfinished Report',
            dueDate: today,
          ));
      await storage.saveJournalEntry(JournalEntry(
        date: today,
        mood: 'Happy',
        reflection: reflection,
        completedTasks: 1,
        totalTasks: 3,
        productivityScore: 89,
      ));
      await storage.saveJournalEntry(JournalEntry(
        date: older,
        mood: 'Anxious',
        reflection: ' ',
        completedTasks: 0,
        totalTasks: 1,
        productivityScore: 33,
      ));
      // Insert the latest manual entry last so rendering cannot depend on
      // insertion order. The generated summary belongs ahead of both entries.
      await storage.saveJourneyEntry(JourneyEntry(
        id: 'older-note',
        date: yesterday,
        type: 'Routine update',
        title: 'Yesterday Note',
        description: 'I rescheduled the routine.',
        colorValue: 0xFF336699,
        imageUrl: remoteReference,
      ));
      await storage.saveJourneyEntry(JourneyEntry(
        id: 'morning-note',
        date: DateTime(today.year, today.month, today.day, 9),
        type: 'Habit progress',
        title: 'Morning Update',
        description: '',
        colorValue: 0xFF336699,
      ));
      await storage.saveJourneyEntry(JourneyEntry(
        id: 'photo-check',
        date: DateTime(today.year, today.month, today.day, 15),
        type: 'Weekly achievement',
        title: 'Evidence Photo',
        description: 'Original is kept with the release notes.',
        relatedTaskName: 'Finish Export',
        colorValue: 0xFF336699,
        imageUrl: attachment,
      ));
    });

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 3000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      home: JourneyTimelineView(hiveService: storage),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Completed tasks'), findsWidgets);
    expect(find.text('Habit updates'), findsWidgets);
    expect(find.text('Finish Export'), findsNWidgets(2),
        reason: 'The task appears in the completed list and as a photo link');
    expect(find.text('Afternoon Walk'), findsOneWidget);
    expect(find.text('Unfinished Report'), findsNothing);
    expect(find.text(reflection), findsOneWidget);
    expect(find.text('😊'), findsOneWidget);
    expect(find.text('89% productivity'), findsOneWidget);
    expect(find.text('😟'), findsOneWidget);
    expect(find.text('33% productivity'), findsOneWidget);
    expect(find.text(attachment), findsOneWidget);
    expect(find.text(remoteReference), findsOneWidget);
    expect(
        find.byWidgetPredicate(
            (widget) => widget is Image && widget.image is NetworkImage),
        findsNothing);
    expect(find.byTooltip('Delete entry'), findsNWidgets(3),
        reason: 'Only manually logged content can be deleted');

    double position(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(position('Today’s activity'), lessThan(position('Evidence Photo')));
    expect(position('Evidence Photo'), lessThan(position('Morning Update')));
    expect(position('Morning Update'), lessThan(position('Yesterday Note')));
    expect(position('Yesterday Note'), lessThan(position('Monthly Journey')));
    expect(position('Monthly Journey'), lessThan(position('Anxious')));
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(320, 900);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
        child: child!,
      ),
      home: JourneyTimelineView(hiveService: storage),
    ));
    await tester.pumpAndSettle();
    expect(find.text('89% productivity'), findsOneWidget);
    expect(find.text(reflection), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
