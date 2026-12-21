import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/constants/dashboard_themes.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/day_view.dart';
import 'package:momentum/screens/home_views.dart';
import 'package:momentum/screens/month_view.dart';
import 'package:momentum/screens/week_view.dart';
import 'package:momentum/screens/year_view.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/period_progress_bubble_map.dart';
import 'package:momentum/widgets/productivity_period_summary.dart';

Task _done(String name, DateTime date, int minutes,
        {bool important = false, bool urgent = false}) =>
    Task(
      task: name,
      dueDate: date,
      done: true,
      status: 'Completed',
      estimatedMinutes: minutes,
      important: important,
      urgent: urgent,
    );

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late HiveService storage;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('calendar_scores_');
    Hive.init(directory.path);
    storage = HiveService.forTesting(
        boxName: 'calendar', apiBaseUrl: '', webSocketUrl: '');
    await storage.init();
    final january = DateTime(2025, 1, 1);
    final box = Hive.box<List>(storage.boxName);
    await box.putAll({
      '2024-02-01': [_done('February review', DateTime(2024, 2, 1), 60)],
      '2024-02-29': [
        _done('Leap day delivery', DateTime(2024, 2, 29), 60, urgent: true),
      ],
      '2024-03-01': [
        _done('March handover', DateTime(2024, 3, 1), 120,
            important: true, urgent: true),
      ],
      '2024-12-30': [
        _done('December deadline', DateTime(2024, 12, 30), 60,
            important: true, urgent: true),
      ],
      '2025-01-01': [
        Task(
            task: 'New year project',
            dueDate: january,
            status: 'In Progress',
            steps: [
              TaskStep(
                name: 'Review',
                status: 'Completed',
                minutes: 90,
                actualMinutes: 30,
                important: true,
                completedAt: january.add(const Duration(hours: 9)),
              ),
              TaskStep(
                name: 'Send update',
                status: 'Completed',
                minutes: 15,
                urgent: true,
              ),
              TaskStep(name: 'Unfinished draft', minutes: 180, important: true),
            ]),
      ],
      '2025-01-02': [
        Task(task: 'Await approval', dueDate: DateTime(2025, 1, 2))
      ],
      '2025-01-03': [
        Task(
            task: 'Canceled plan',
            dueDate: DateTime(2025, 1, 3),
            status: 'Cancelled'),
      ],
      '2025-01-05': [_done('Sunday wrap up', DateTime(2025, 1, 5), 30)],
      '2025-01-06': [
        _done('Next Monday task', DateTime(2025, 1, 6), 120, important: true),
      ],
    });
  });

  tearDown(() async {
    await binding.runAsync(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
  });

  Future<void> mount(WidgetTester tester, Widget page,
      {double width = 1000, double height = 1400}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.pumpAndSettle();
  }

  Future<void> openSummary(WidgetTester tester, String button) async {
    final summary = find.text(button);
    if (summary.evaluate().isEmpty) {
      await tester.scrollUntilVisible(summary, 500,
          scrollable: find.byType(Scrollable).first);
    }
    await tester.ensureVisible(summary);
    await tester.tap(summary);
    await tester.pumpAndSettle();
  }

  testWidgets('calendar progress identifies passed, current and remaining',
      (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await mount(
          tester,
          Scaffold(
            body: PeriodProgressBubbleMap(
              theme: DashboardThemeStyle.of(storage.getDashboardTheme(),
                  palette: storage.getDashboardPalette()),
              title: 'Day progress',
              subtitle: 'One hour passed',
              totalItems: 3,
              passedItems: 1,
              currentIndex: 1,
              itemsPerRow: 3,
              currentLabel: 'Now',
              tooltipBuilder: (index) => 'Hour ${index + 1}',
            ),
          ));

      expect(find.bySemanticsLabel('Hour 1, Passed'), findsOneWidget);
      expect(find.bySemanticsLabel('Hour 2, Now'), findsOneWidget);
      expect(find.bySemanticsLabel('Hour 3, Remaining'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  test('A reopened task keeps its date bucket when its timestamp shifts',
      () async {
    final calendarDay = DateTime(2024, 3, 31);
    final decodedDueDate = DateTime(2024, 3, 30, 21, 45);
    final task = Task(task: 'Late shift', dueDate: decodedDueDate);
    await Hive.box<List>(storage.boxName).put('2024-03-31', [task]);
    await Hive.close();
    await storage.init();

    final reopened = storage
        .getTasksForDate(calendarDay)
        .singleWhere((item) => item.id == task.id);
    expect(reopened.dueDate, DateTime(2024, 3, 31, 21, 45));
    expect(
        storage
            .getMasterTaskOccurrencesForDate(calendarDay)
            .singleWhere((item) => item.id == task.id)
            .dueDate,
        reopened.dueDate);
    expect(storage.findStoredTask(task.id)?.dueDate, reopened.dueDate);
    expect(
        storage
            .getTasksForDate(decodedDueDate)
            .any((item) => item.id == task.id),
        isFalse);
    expect(
        (Hive.box<List>(storage.boxName).get('2024-03-31')!.single as Task)
            .dueDate,
        decodedDueDate);
  });

  testWidgets('Plan keeps its date picker inside the supported range',
      (tester) async {
    await mount(tester, PlanView(service: storage));

    Finder periodButton(String tooltip) => find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == tooltip);

    Future<void> chooseDate(String input) async {
      await tester.tap(find.byTooltip('Choose a date'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Switch to input'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), input);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }

    await chooseDate('01/01/1900');
    for (final scale in ['Day', 'Week', 'Month', 'Year']) {
      await tester.tap(find.widgetWithText(ChoiceChip, scale));
      await tester.pumpAndSettle();
      final previous = periodButton('Previous ${scale.toLowerCase()}');
      await tester.tap(previous);
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(previous).onPressed, isNull);
    }
    await chooseDate('12/31/2200');
    for (final scale in ['Day', 'Week', 'Month', 'Year']) {
      await tester.tap(find.widgetWithText(ChoiceChip, scale));
      await tester.pumpAndSettle();
      final next = periodButton('Next ${scale.toLowerCase()}');
      expect(tester.widget<IconButton>(next).onPressed, isNull);
    }
    await tester.tap(find.byTooltip('Choose a date'));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Day arrows cross leap day and daylight-saving dates',
      (tester) async {
    final selected = <DateTime>[];
    await mount(
        tester,
        DayView(
          hiveService: storage,
          initialDate: DateTime(2024, 2, 28),
          onDateChanged: selected.add,
        ));
    for (final date in [DateTime(2024, 2, 29), DateTime(2024, 3, 1)]) {
      await tester.tap(find.byTooltip('Next day'));
      await tester.pumpAndSettle();
      expect(selected.last, date);
    }

    for (final transition in [DateTime(2024, 3, 31), DateTime(2024, 10, 27)]) {
      await tester.pumpWidget(MaterialApp(
          home: DayView(
        hiveService: storage,
        initialDate: transition,
        onDateChanged: selected.add,
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Next day'));
      await tester.pumpAndSettle();
      expect(selected.last,
          DateTime(transition.year, transition.month, transition.day + 1));
      await tester.tap(find.byTooltip('Previous day'));
      await tester.pumpAndSettle();
      expect(selected.last, transition);
    }
  });

  testWidgets('A task scheduled at the calendar limit can open its date picker',
      (tester) async {
    await tester.runAsync(HiveService.instance.init);
    await mount(
        tester, WeekView(hiveService: storage, initialDate: DateTime(1900)));
    await tester.tap(find.widgetWithText(FilledButton, 'Add task'));
    await tester.pumpAndSettle();
    final selectDate = find.widgetWithText(TextButton, 'Select');
    await tester.ensureVisible(selectDate);
    await tester.tap(selectDate);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(DatePickerDialog), findsOneWidget);
  });

  testWidgets('Week follows Monday through Sunday across the year boundary',
      (tester) async {
    final selected = <DateTime>[];
    final opened = <DateTime>[];
    final jan1 = DateTime(2025, 1, 1);
    await mount(
        tester,
        WeekView(
          hiveService: storage,
          initialDate: jan1,
          onDateChanged: selected.add,
          onOpenDate: opened.add,
        ),
        width: 390,
        height: 2200);
    expect(find.textContaining('December deadline'), findsOneWidget);
    expect(find.textContaining('New year project'), findsOneWidget);
    expect(find.textContaining('Sunday wrap up'), findsOneWidget);
    expect(find.textContaining('Next Monday task'), findsNothing);
    await tester.tap(find.text('Wed, 1 Jan'));
    expect(opened, [jan1]);

    await openSummary(tester, 'Week summary');
    expect(find.text('158 / 11200'), findsOneWidget);
    expect(find.text('2.3 hrs'), findsOneWidget);
    expect(find.text('53 pts'), findsOneWidget);
    expect(find.text('Daily Breakdown'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final next = find.byTooltip('Next week');
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(selected, [DateTime(2025, 1, 6)]);
    expect(find.textContaining('Next Monday task'), findsOneWidget);
    expect(find.textContaining('December deadline'), findsNothing);
    expect(find.text('160 / 11200'), findsOneWidget);

    final previous = find.byTooltip('Previous week');
    await tester.ensureVisible(previous);
    await tester.tap(previous);
    await tester.pumpAndSettle();
    expect(selected.last, DateTime(2024, 12, 30));
    expect(find.text('158 / 11200'), findsOneWidget);

    await tester.pumpWidget(MaterialApp(
        home: WeekView(
      hiveService: storage,
      initialDate: DateTime(2025, 1, 6),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mon, 6 Jan'));
    await tester.pumpAndSettle();
    expect(tester.widget<DayView>(find.byType(DayView)).initialDate,
        DateTime(2025, 1, 6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Month includes leap day and counts only completed phase time',
      (tester) async {
    await mount(tester,
        MonthView(hiveService: storage, initialDate: DateTime(2024, 2, 15)));
    await openSummary(tester, 'Month summary');
    final card = find.byType(ProductivityPeriodSummaryCard);
    var stats = tester.widget<ProductivityPeriodSummaryCard>(card).stats;
    expect(stats.totalDays, 29);
    expect(stats.totalPoints, 60);
    expect(stats.activeDays, 2);
    expect(stats.bestDay?.date, DateTime(2024, 2, 29));
    expect(stats.worstDay?.date, DateTime(2024, 2, 1));
    expect(stats.bestInterval?.label, 'Week 5');
    expect(stats.worstInterval?.label, 'Week 1');
    expect(find.text('60 / 46400'), findsOneWidget);
    expect(find.byTooltip('2024-02-29: 3% • 50 pts'), findsOneWidget);

    await tester.pumpWidget(MaterialApp(
        home: MonthView(
      hiveService: storage,
      initialDate: DateTime(2025, 1, 10),
    )));
    await tester.pumpAndSettle();
    stats = tester.widget<ProductivityPeriodSummaryCard>(card).stats;
    expect(stats.totalDays, 31);
    expect(stats.totalPoints, 218);
    expect(stats.completedTasks, 2);
    expect(stats.pendingTasks, 33);
    expect(stats.overdueTasks, 33);
    expect(stats.completedPhases, 2);
    expect(stats.importantHours, 2.5);
    expect(stats.urgentHours, 0.25);
    expect(stats.neitherHours, 0.5);
    expect(stats.bothHours, 0);
    expect(stats.totalHours, 3.25);
    expect(find.text('218 / 49600'), findsOneWidget);
    expect(find.byTooltip('2025-01-01: 3% • 53 pts'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Year compares activity by calendar month and excludes next year',
      (tester) async {
    await mount(
        tester,
        YearView(
          hiveService: storage,
          initialDate: DateTime(2024, 12),
          showPeriodControls: false,
        ));
    await openSummary(tester, 'Year summary');
    final stats = tester
        .widget<ProductivityPeriodSummaryCard>(
            find.byType(ProductivityPeriodSummaryCard))
        .stats;
    expect(stats.totalDays, 366);
    expect(stats.intervals, hasLength(12));
    expect(stats.totalPoints, 360);
    expect(stats.activeDays, 4);
    expect(stats.intervals[0].points, 0);
    expect(stats.intervals[1].points, 60);
    expect(stats.bestInterval?.label, 'Mar');
    expect(stats.worstInterval?.label, 'Feb');
    expect(find.text('Best Month'), findsOneWidget);
    expect(find.text('Worst Month'), findsOneWidget);
    expect(find.text('360 / 585600'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
