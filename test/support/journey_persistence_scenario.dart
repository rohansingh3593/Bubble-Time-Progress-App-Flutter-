import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/main.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/screens/home_views.dart';
import 'package:momentum/screens/journey_timeline_view.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/task_row.dart';

import 'hive_widget_interaction.dart';

void registerJourneyPersistenceScenario(
  Future<Directory> Function() tempRoot, {
  Size? viewportSize,
}) {
  final storage = HiveService.instance;
  testWidgets(
      'edit, complete, reopen and reschedule captured work with a linked milestone',
      (tester) async {
    if (viewportSize != null) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = viewportSize;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    final root = await tester.runAsync(tempRoot);
    final directory = await tester.runAsync(() => root!.createTemp('journey_'));
    addTearDown(() async {
      await Hive.close();
      await directory!.delete(recursive: true);
    });

    Future<void> mount() async {
      await tester.runAsync(() async {
        Hive.init(directory!.path);
        await storage.init();
      });
      await tester.pumpWidget(MyApp(
        hiveService: storage,
        fontFamilyOverride: 'Roboto',
      ));
      await tester.pumpAndSettle();
    }

    final navigation = find.byWidgetPredicate(
      (widget) => widget is NavigationBar || widget is NavigationRail,
      description: 'main navigation bar or rail',
    );
    Finder destination(String label) =>
        find.descendant(of: navigation, matching: find.text(label));

    Future<void> openJourney() async {
      await tapVisible(tester, destination('More'));
      final search = find.descendant(
        of: find.byType(MoreView),
        matching: find.byType(TextField),
      );
      await tester.enterText(search, 'missing feature');
      await tester.pumpAndSettle();
      expect(find.text('No matching features'), findsOneWidget);
      await tester.enterText(search, 'jOuRnEy');
      await tester.pumpAndSettle();
      await tapVisible(tester, find.widgetWithText(ListTile, 'Journey'));
      expect(find.byType(JourneyTimelineView), findsOneWidget);
    }

    Future<void> enterPickerDate(Finder opener, DateTime date) async {
      final formatted = MaterialLocalizations.of(tester.element(opener))
          .formatCompactDate(date);
      await tapVisible(tester, opener);
      await tapVisible(tester, find.byTooltip('Switch to input'));
      final picker = find.byType(DatePickerDialog);
      await tester.enterText(
          find.descendant(of: picker, matching: find.byType(TextFormField)),
          formatted);
      await tapVisible(
          tester, find.descendant(of: picker, matching: find.text('OK')));
      expect(picker, findsNothing);
    }

    await mount();
    const draftTitle = 'Draft Release Notes';
    const taskTitle = 'Ship Release Notes';
    final day = DateUtils.dateOnly(DateTime.now());
    await tapVisible(tester, find.widgetWithText(FilledButton, 'Add task'));
    final taskName = find.widgetWithText(TextField, 'Task Name *');
    await tester.enterText(taskName, draftTitle);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(taskName).controller?.text, draftTitle);
    final addTask = find.widgetWithText(ElevatedButton, 'Add Task');
    await tapAndWaitForHive(
        tester,
        addTask,
        () =>
            storage
                .getTasksForDate(day)
                .any((task) => task.task == draftTitle) &&
            !tester.any(taskName),
        expected: 'The capture dialog saves the task to Today and closes',
        describeFailure: () {
      final matches = storage
          .getTasksForDate(day)
          .where((task) => task.task == draftTitle)
          .length;
      return 'Matching tasks on Today: $matches. '
          'Editor still visible: ${tester.any(taskName)}. '
          'Save error visible: ${tester.any(find.textContaining('Could not save'))}.';
    });
    final task = storage
        .getTasksForDate(day)
        .singleWhere((task) => task.task == draftTitle);

    final saveTask = find.widgetWithText(ElevatedButton, 'Save task');
    await tapVisible(tester, find.text(draftTitle));
    expect(tester.widget<TextField>(taskName).controller?.text, draftTitle);
    await tester.enterText(taskName, taskTitle);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tapAndWaitForHive(
      tester,
      saveTask,
      () =>
          storage.findStoredTask(task.id)?.task == taskTitle &&
          !tester.any(taskName),
      expected: 'Saving the edit keeps the original task ID',
    );

    Finder checkBox(String label) => find.byWidgetPredicate(
          (widget) => widget is Checkbox && widget.semanticLabel == label,
          description: label,
        );
    final complete = checkBox('Complete $taskTitle');
    await tapAndWaitForHive(
      tester,
      complete,
      () =>
          storage.findStoredTask(task.id)?.isCompleted == true &&
          tester.any(find.text('Completed (1)')),
      expected: 'Completion moves the captured task into the completed section',
    );
    await tapVisible(tester, find.text('Completed (1)'));
    final reopen = checkBox('Reopen $taskTitle');
    expect(tester.widget<Checkbox>(reopen).value, isTrue);
    await tapAndWaitForHive(
      tester,
      reopen,
      () =>
          storage.findStoredTask(task.id)?.isCompleted == false &&
          tester.any(complete),
      expected: 'Reopening returns the same task to the pending section',
    );
    expect(tester.widget<Checkbox>(complete).value, isFalse);

    await openJourney();
    await tapVisible(tester, find.text('Log journey'));
    final saveEntry = find.widgetWithText(ElevatedButton, 'Save entry');
    await tapVisible(tester, saveEntry);
    expect(find.text('Enter a journey title'), findsOneWidget);
    expect(
        storage
            .getAllJourneyEntries()
            .where((entry) => !entry.isAutoDailySummary),
        isEmpty);

    const title = 'Release Notes Published';
    const reflection = 'Reviewed the changes with the support team.';
    await tester.enterText(find.widgetWithText(TextField, 'Title *'), title);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final entryDialog = find.widgetWithText(AlertDialog, 'Add journey entry');
    final entryType = find.descendant(
        of: entryDialog,
        matching: find.byType(DropdownButtonFormField<String>));
    final relatedTask = find.descendant(
        of: entryDialog, matching: find.byType(DropdownButtonFormField<Task?>));
    await tapVisible(tester, entryType);
    await tapVisible(tester, find.text('Milestone').hitTestable().last);
    await tapVisible(tester, relatedTask);
    await tapVisible(tester, find.text(taskTitle).hitTestable().last);
    final description =
        find.widgetWithText(TextField, 'Reflection / Description');
    await tester.ensureVisible(description);
    await tester.enterText(description, reflection);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tapAndWaitForHive(
        tester,
        saveEntry,
        () =>
            storage
                .getAllJourneyEntries()
                .any((entry) => entry.title == title) &&
            !tester.any(saveEntry),
        expected: 'Saving the milestone returns to the journey chart');
    final stored = storage
        .getAllJourneyEntries()
        .singleWhere((entry) => entry.title == title);
    expect(stored.type, 'Milestone');
    expect(stored.relatedTaskName, taskTitle);
    expect(DateUtils.isSameDay(stored.date, day), isTrue);
    expect(stored.description, reflection);
    expect(find.text(title), findsOneWidget);

    await tapVisible(tester, find.byTooltip('Delete entry').last);
    await tapAndWaitForHive(
        tester,
        find.widgetWithText(FilledButton, 'Delete'),
        () =>
            !storage
                .getAllJourneyEntries()
                .any((entry) => entry.id == stored.id) &&
            tester.any(find.text('Undo')),
        expected: 'Deleting the milestone removes it and offers Undo');
    expect(find.text(title), findsNothing);
    await tapAndWaitForHive(
        tester,
        find.text('Undo'),
        () =>
            storage
                .getAllJourneyEntries()
                .any((entry) => entry.id == stored.id) &&
            tester.any(find.text(title)),
        expected: 'Undo restores the original milestone');

    ScaffoldMessenger.of(tester.element(find.byType(JourneyTimelineView)))
        .removeCurrentSnackBar();
    await tapVisible(tester, destination('Today'));
    await tapVisible(tester, find.text(taskTitle));
    final nextMonth = DateTime(day.year, day.month + 1);
    await enterPickerDate(find.widgetWithText(TextButton, 'Select'), nextMonth);
    await tapAndWaitForHive(
      tester,
      saveTask,
      () =>
          DateUtils.isSameDay(
              storage.findStoredTask(task.id)?.dueDate, nextMonth) &&
          !tester.any(taskName),
      expected: 'Editing the due date moves the same task into the next month',
    );
    expect(find.text(taskTitle), findsNothing);
    expect(storage.getTasksForDate(day).where((item) => item.id == task.id),
        isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(Hive.close);
    await mount();
    await openJourney();
    await tester.scrollUntilVisible(
      find.text(title),
      180,
      scrollable: find.descendant(
          of: find.byType(JourneyTimelineView),
          matching: find.byType(Scrollable)),
    );
    expect(find.text(title), findsOneWidget);
    expect(find.text(reflection), findsOneWidget);
    final entries =
        storage.getAllJourneyEntries().where((entry) => entry.title == title);
    expect(entries.single.toStorageList(), stored.toStorageList());
    final reopenedTask = storage
        .getTasksForDate(nextMonth)
        .singleWhere((item) => item.id == task.id);
    expect(reopenedTask.task, taskTitle);
    expect(reopenedTask.isCompleted, isFalse);
    expect(storage.getTasksForDate(day).where((item) => item.id == task.id),
        isEmpty);

    await tapVisible(tester, destination('Plan'));
    await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Day'));
    await enterPickerDate(find.byTooltip('Choose a date'), nextMonth);
    final plannedTask = find.widgetWithText(TaskRow, taskTitle);
    expect(plannedTask, findsOneWidget);
    final futureCheckbox =
        find.descendant(of: plannedTask, matching: find.byType(Checkbox));
    expect(tester.widget<Checkbox>(futureCheckbox).onChanged, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
