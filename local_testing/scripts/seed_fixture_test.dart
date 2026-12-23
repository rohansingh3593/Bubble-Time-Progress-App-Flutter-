import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/constants/dashboard_themes.dart';
import 'package:momentum/main.dart';
import 'package:momentum/screens/task_screen.dart';
import 'package:momentum/screens/goal_dashboard_view.dart';
import 'package:momentum/screens/journal_view.dart';
import 'package:momentum/screens/productivity_timeline_view.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/journey_entry.dart';
import 'package:momentum/models/motivation_motto.dart';
import 'package:momentum/models/reward_money.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/hive_service.dart';

typedef Row = Map<String, dynamic>;

void main() {
  final base = Directory(Platform.environment['MOMENTUM_QA_ARTIFACTS']!);
  final staging = Directory(Platform.environment['MOMENTUM_QA_STAGE']!);
  final expectedParent = Directory('${base.path}/storage')
      .resolveSymbolicLinksSync();
  final stagePath = staging.resolveSymbolicLinksSync();
  if (!stagePath.startsWith('$expectedParent${Platform.pathSeparator}.seed-') ||
      staging.listSync().isNotEmpty) {
    throw StateError('Expected an empty, dedicated seed staging directory.');
  }

  Object load(String name) =>
      jsonDecode(File('${base.path}/test_data/$name.json').readAsStringSync())
          as Object;
  List<Row> rows(String name) => (load(name) as List).cast<Row>();
  DateTime date(Row row, String key) => DateTime.parse(row[key] as String);

  final manifest = load('manifest') as Row;
  final anchor = date(manifest, 'anchor');
  final source = rows('tasks');
  final magic = {for (final row in rows('magic_todo')) row['taskId']: row};
  final steps = <String, List<TaskStep>>{};
  for (final row in rows('subtasks')) {
    (steps[row['taskId'] as String] ??= []).add(TaskStep.fromMap(row));
  }

  final hive = HiveService.instance;
  final inventory = <String, Object>{};
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  test(
    'seed with branch services, close Hive and verify reopened records',
    () async {
      Hive.init(staging.path);
      addTearDown(Hive.close);
      await hive.init();
      expect(hive.cloudSyncAvailable, isFalse);

      final expectedCategories = hive.getCategories().toList();
      final categoryNames = expectedCategories
          .map((name) => name.toLowerCase())
          .toSet();
      for (final name in (load('categories') as List).cast<String>()) {
        await hive.addCategory(name);
        if (categoryNames.add(name.toLowerCase())) {
          expectedCategories.add(name);
        }
      }

      for (final row in source) {
        final id = row['id'] as String;
        final day = date(row, 'dueDate');
        await hive.addTask(
          day,
          Task(
            id: id,
            task: row['task'] as String,
            dueDate: day,
            category: row['category'] as String,
            priority: row['priority'] as String,
            description: row['description'] as String,
            done: row['done'] as bool,
            status: row['status'] as String,
            delegatedTo: row['delegatedTo'] as String?,
            repeatTask: row['repeatTask'] as bool,
            repeatFrequency: row['repeatFrequency'] as String?,
            recurringSeriesId: row['recurringSeriesId'] as String?,
            routineEnabled: row['routineEnabled'] as bool,
            urgent: row['urgent'] as bool,
            important: row['important'] as bool,
            estimatedMinutes: row['estimatedMinutes'] as int,
            hourSlot: row['hourSlot'] as int?,
            colorValue: row['colorValue'] as int,
            steps: steps[id] ?? const [],
            magicEstimate: TaskEstimate.fromMap(magic[id]?['estimate']),
          ),
        );
      }

      for (final row in rows('journals')) {
        final day = date(row, 'date');
        final dayTasks = hive
            .getTasksForDate(day)
            .where((task) => !hive.isDailyJournalTask(task))
            .toList();
        final done = dayTasks.where((task) => task.done).length;
        await hive.saveJournalEntry(
          JournalEntry(
            date: day,
            mood: row['mood'] as String,
            reflection: row['reflection'] as String,
            completedTasks: done,
            totalTasks: dayTasks.length,
            productivityScore: dayTasks.isEmpty
                ? 0
                : (100 * done / dayTasks.length).round(),
          ),
        );
      }

      for (final row in rows('instructions')) {
        final options = (row['options'] as List)
            .cast<Row>()
            .map(
              (option) => InstructionOption(
                id: option['id'] as String,
                name: option['name'] as String,
                bonusPoints: option['bonusPoints'] as int,
                pointsEarned: option['pointsEarned'] as int,
              ),
            )
            .toList();
        final instruction = InstructionRule(
          id: row['id'] as String,
          name: row['name'] as String,
          description: row['description'] as String,
          linkedTask: row['linkedTask'] as String,
          linkedPhase: row['linkedPhase'] as String,
          repeatType: row['repeatType'] as String,
          enabled: row['enabled'] as bool,
          archived: row['archived'] as bool,
          streakTracking: row['streakTracking'] as bool,
          createdAt: date(row, 'createdAt'),
          options: options,
        );
        await hive.saveInstruction(instruction);
        final event = (row['history'] as List).cast<Row>().single;
        await hive.updateInstructionStatus(
          instruction,
          date(event, 'date'),
          event['status'] as String,
          option: options.first,
        );
      }

      for (final row in rows('journey')) {
        await hive.saveJourneyEntry(
          JourneyEntry(
            id: row['id'] as String,
            date: date(row, 'date'),
            type: row['type'] as String,
            title: row['title'] as String,
            description: row['description'] as String,
            relatedTaskName: row['relatedTaskName'] as String,
            colorValue: row['colorValue'] as int,
          ),
        );
      }
      for (final row in rows('mottos')) {
        await hive.saveMotivationMotto(MotivationMotto.fromMap(row));
      }

      for (final row in rows('productivity')) {
        await hive.recalculateProductivitySnapshotForDate(date(row, 'date'));
      }

      for (final row in rows('rewards')) {
        await hive.saveRewardGoal(
          RewardGoal(
            id: row['id'] as String,
            name: row['name'] as String,
            targetAmountRupees: row['targetAmountRupees'] as int,
            savedAmountRupees: row['savedAmountRupees'] as int,
            status: row['status'] as String,
            description: row['description'] as String,
            priority: row['priority'] as String,
            category: row['category'] as String,
            createdAt: date(row, 'createdAt'),
            deadline: date(row, 'deadline'),
            completedAt: row['completedAt'] == null
                ? null
                : date(row, 'completedAt'),
          ),
        );
      }
      if (hive.getRewardMoneySummary().availableRupees > 1) {
        final goal = hive.getRewardGoals().firstWhere(
          (goal) =>
              !goal.isAchieved && goal.status == RewardGoal.statusInProgress,
        );
        await hive.fundRewardGoal(
          goal: goal,
          amountRupees: 1,
          note: 'Weekly savings transfer',
        );
        await hive.withdrawRewardMoney(
          amountRupees: 1,
          reason: 'Sample reward spending',
          note: 'Synthetic test transaction',
          date: anchor,
        );
        await expectLater(
          hive.withdrawRewardMoney(amountRupees: 0, reason: 'Invalid amount'),
          throwsArgumentError,
        );
      }

      final settings = load('settings') as Row;
      final profile = settings['profile'] as Row;
      await hive.saveUserProfile(
        hive.getUserProfile().copyWith(
          fullName: profile['fullName'] as String,
          nickname: profile['nickname'] as String,
          occupation: profile['occupation'] as String,
          bio: profile['bio'] as String,
          birthday: profile['birthday'] as String,
          favoriteTheme: profile['favoriteTheme'] as String,
          avatarBorderStyle: profile['avatarBorderStyle'] as String,
          profilePhotoPath: profile['profilePhotoPath'] as String,
          photoHistory: (profile['photoHistory'] as List).cast<String>(),
        ),
      );
      final delegates = (settings['delegates'] as List).cast<String>();
      for (final name in delegates) {
        await hive.addDelegate(name);
      }
      await hive.setStartScreen(settings['startScreen'] as int);
      await hive.setDashboardTheme(
        DashboardThemeType.values.byName(settings['theme'] as String),
      );
      await hive.setDashboardPalette(
        DashboardPaletteType.values.byName(settings['palette'] as String),
      );
      await hive.setAppFontFamily(
        AppFontFamily.values.byName(settings['fontFamily'] as String),
      );
      await hive.setAppFontScale(
        AppFontScale.values.byName(settings['fontScale'] as String),
      );
      await hive.setAppFontWeight(
        AppFontWeightChoice.values.byName(settings['fontWeight'] as String),
      );
      await hive.setDashboardLayoutStyle(
        DashboardLayoutStyle.values.byName(settings['layout'] as String),
      );
      await hive.setDashboardCardAnimationStyle(
        DashboardCardAnimationStyle.values.byName(
          settings['cardAnimation'] as String,
        ),
      );
      await hive.setDashboardAnimationSpeed(
        DashboardAnimationSpeed.values.byName(
          settings['animationSpeed'] as String,
        ),
      );
      await hive.setDashboardChartStyle(
        DashboardChartStyle.values.byName(settings['chartStyle'] as String),
      );
      await hive.setDashboardIconPack(
        DashboardIconPack.values.byName(settings['iconPack'] as String),
      );
      await hive.setFollowSystemTheme(settings['systemTheme'] as bool);
      await hive.setAutoDayNight(settings['autoDayNight'] as bool);
      await hive.setAdaptiveColors(settings['adaptiveColors'] as bool);
      await hive.saveMottoReminderSettings(
        MottoReminderSettings.fromMap(settings['mottos'] as Row),
      );

      await Hive.close();
      await hive.init();
      final box = Hive.box<List>('tasksBox');
      final stored = {
        for (final key in box.keys.whereType<String>().where(
          (key) => DateTime.tryParse(key) != null,
        ))
          for (final task in box.get(key)!.whereType<Task>()) task.id: task,
      };
      expect(stored.keys, unorderedEquals(source.map((row) => row['id'])));
      for (final row in source) {
        final task = stored[row['id']]!;
        expect(task.dueDate, date(row, 'dueDate'));
        expect(task.done, row['done']);
        expect(task.category, row['category']);
        expect(task.status, row['status']);
        expect(task.delegatedTo, row['delegatedTo']);
        expect(task.hourSlot, row['hourSlot']);
        expect(task.urgent, row['urgent']);
        expect(task.repeatTask, row['repeatTask']);
        expect(task.repeatFrequency, row['repeatFrequency']);
        expect(task.recurringSeriesId, row['recurringSeriesId']);
        expect(task.routineEnabled, row['routineEnabled']);
        expect(task.magicEstimate?.toMap(), magic[row['id']]?['estimate']);
        expect(
          task.steps!.map((step) => step.toMap()).toList(),
          (steps[row['id']] ?? []).map((step) => step.toMap()).toList(),
        );
      }
      final journalEntries = hive.getAllJournalEntries();
      expect(
        journalEntries.map((entry) => entry.reflection),
        unorderedEquals(rows('journals').map((row) => row['reflection'])),
      );
      expect(
        hive.getRewardGoals().map((goal) => goal.id),
        unorderedEquals(rows('rewards').map((row) => row['id'])),
      );
      final savedDays = hive
          .getProductivitySnapshots()
          .map((item) => item.date)
          .toSet();
      expect(
        savedDays,
        containsAll(rows('productivity').map((row) => date(row, 'date'))),
      );
      expect(hive.getCategories(), expectedCategories);
      expect(hive.getDelegates(), delegates);
      expect(hive.getDashboardPalette().name, settings['palette']);
      expect(hive.getAppFontFamily().name, settings['fontFamily']);
      expect(hive.getUsername(), profile['fullName']);
      final rules = rows('instructions');
      expect(
        hive.getInstructions().length,
        rules.where((rule) => rule['archived'] == false).length,
      );
      expect(
        box.keys
            .whereType<String>()
            .where((key) => key.startsWith('__instruction__'))
            .length,
        rules.length,
      );
      expect(
        hive
            .getAllJourneyEntries()
            .where((entry) => !entry.isAutoDailySummary)
            .map((entry) => (entry.id, entry.relatedTaskName)),
        containsAll(
          rows('journey').map((row) => (row['id'], row['relatedTaskName'])),
        ),
      );
      final mottos = hive.getMotivationMottos();
      expect(
        mottos.map((motto) => motto.toMap()),
        unorderedEquals(
          rows('mottos').map((row) => MotivationMotto.fromMap(row).toMap()),
        ),
      );
      inventory.addAll({
        'anchor': manifest['anchor'] as String,
        'tasks': stored.length,
        'magic_todo': stored.values
            .where((task) => task.magicEstimate != null)
            .length,
        'subtasks': stored.values.fold<int>(
          0,
          (int total, task) => total + task.steps!.length,
        ),
        'habits': stored.values
            .map((task) => task.recurringSeriesId)
            .whereType<String>()
            .toSet()
            .length,
        'journals': journalEntries.length,
        'rewards': hive.getRewardGoals().length,
        'reward_ledger': hive.getRewardLedgerEntries().length,
        'productivity_fixture_days': rows('productivity').length,
        'productivity_total_snapshots': savedDays.length,
        'categories': hive.getCategories().length,
        'instructions': rules.length,
        'active_instruction_list': hive.getInstructions().length,
        'journey': rows('journey').length,
        'mottos': mottos.length,
        'settings': 1,
      });
    },
  );

  testWidgets(
    'show seeded task and nested checklist in the real Flutter widgets',
    (tester) async {
      Hive.init(staging.path);
      // Real file operations must run outside the widget test fake clock.
      await tester.runAsync(hive.init);
      addTearDown(Hive.close);
      await tester.view.resetForQa();
      await tester.pumpWidget(
        MyApp(hiveService: hive, fontFamilyOverride: 'Roboto'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Today'), findsWidgets);
      await tester.pumpWidget(
        MaterialApp(
          home: TaskScreen(date: anchor, hiveService: hive),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        source.first['task'] as String,
      );
      await tester.pumpAndSettle();
      expect(find.text(source.first['task'] as String), findsWidgets);
      final checklist = find.text('0 of 4 subtasks').first;
      expect(checklist, findsOneWidget);
      await tester.ensureVisible(checklist);
      await tester.tap(checklist);
      await tester.pumpAndSettle();
      expect(find.text('Confirm cursor semantics'), findsWidgets);
      inventory['widget_visibility'] =
          'Seeded task and nested Magic Todo checklist verified';
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('show the seeded journal, reward and productivity data', (
    tester,
  ) async {
    Hive.init(staging.path);
    await tester.runAsync(hive.init);
    addTearDown(Hive.close);
    await tester.view.resetForQa();

    await tester.pumpWidget(
      MaterialApp(
        home: JournalView(hiveService: hive, initialDate: anchor),
      ),
    );
    await tester.pumpAndSettle();
    final reflection = rows('journals').first['reflection'];
    final journalFields = tester.widgetList<TextField>(find.byType(TextField));
    expect(
      journalFields.any((field) => field.controller?.text == reflection),
      isTrue,
    );

    await tester.pumpWidget(
      MaterialApp(home: GoalDashboardView(hiveService: hive)),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
        RegExp('Train Ticket For The Coast', caseSensitive: false),
      ),
      findsWidgets,
    );

    await tester.pumpWidget(
      MaterialApp(home: ProductivityTimelineView(hiveService: hive)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Last 30 days'), findsWidgets);
    expect(hive.getLifetimeProductivityStats().totalPoints, greaterThan(0));

    await tester.pumpWidget(const SizedBox.shrink());
    inventory['widget_surfaces_verified'] = [
      'Today shell',
      'Task search',
      'Magic Todo checklist',
      'Journal editor',
      'Reward goals',
      'Progress timeline and stored lifetime points',
    ];
    File(
      '${staging.path}/inventory.json',
    ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(inventory));
  });
  test(
    'exercise local CRUD, rescheduling and preferences in a separate Hive copy',
    () async {
      final scratchParent = staging;
      final scratch = scratchParent.createTempSync('momentum-crud-');
      final verifiedParent = scratchParent.resolveSymbolicLinksSync();
      if (!scratch.resolveSymbolicLinksSync().startsWith(
        '$verifiedParent${Platform.pathSeparator}momentum-crud-',
      )) {
        throw StateError('CRUD scratch directory escaped the QA temp path.');
      }
      File('${staging.path}/tasksbox.hive')
          .copySync('${scratch.path}/tasksbox.hive');
      Hive.init(scratch.path);
      addTearDown(() async {
        await Hive.close();
        scratch.deleteSync(recursive: true);
      });
      await hive.init();

      final nextDay = DateTime(anchor.year, anchor.month, anchor.day + 1);
      final task = Task(
        id: 'qa-crud-task',
        task: 'Prepare the release checklist',
        dueDate: anchor,
        category: 'Engineering',
        hourSlot: 8,
      );
      await hive.addTask(anchor, task);
      await hive.addTask(anchor, task);
      expect(
        hive.getTasksForDate(anchor).where((item) => item.id == task.id),
        hasLength(1),
      );
      final changed = task.copyWith(
        task: 'Prepare the verified release checklist',
        dueDate: nextDay,
        done: true,
        status: 'Completed',
      );
      await hive.saveTaskChanges(task, changed);
      expect(
        hive.getTasksForDate(anchor).where((item) => item.id == task.id),
        isEmpty,
      );
      expect(hive.findStoredTask(task.id)?.dueDate, nextDay);
      expect(hive.findStoredTask(task.id)?.done, isTrue);
      expect(await hive.deleteTaskByReference(changed), isTrue);
      expect(hive.findStoredTask(task.id), isNull);

      final oldJournal = hive.getJournalEntryForDate(anchor)!;
      await hive.saveJournalEntry(
        JournalEntry(
          date: anchor,
          mood: 'Happy',
          reflection: '${oldJournal.reflection}\nQA editing exercise.',
          completedTasks: oldJournal.completedTasks,
          totalTasks: oldJournal.totalTasks,
          productivityScore: oldJournal.productivityScore,
        ),
      );
      expect(
        hive.getJournalEntryForDate(anchor)?.reflection,
        endsWith('QA editing exercise.'),
      );
      await hive.deleteJournalEntry(anchor);
      expect(hive.getJournalEntryForDate(anchor), isNull);

      const option = InstructionOption(
        id: 'qa-crud-option',
        name: 'Verified',
        bonusPoints: 10,
        pointsEarned: 5,
      );
      final instruction = InstructionRule(
        id: 'qa-crud-rule',
        name: 'Verify the release note',
        createdAt: anchor,
        options: const [option],
      );
      await hive.saveInstruction(instruction);
      await hive.updateInstructionStatus(
        instruction,
        anchor,
        InstructionHistoryEntry.statusFollowed,
        option: option,
      );
      var savedInstruction = hive.getInstructions().singleWhere(
        (item) => item.id == instruction.id,
      );
      expect(savedInstruction.history.single.bonusPoints, 10);
      await hive.updateInstructionStatus(
        savedInstruction,
        anchor,
        InstructionHistoryEntry.statusMissed,
      );
      savedInstruction = hive.getInstructions().singleWhere(
        (item) => item.id == instruction.id,
      );
      expect(
        savedInstruction.history.single.status,
        InstructionHistoryEntry.statusMissed,
      );
      await hive.deleteInstruction(instruction.id);
      expect(
        hive.getInstructions().where((item) => item.id == instruction.id),
        isEmpty,
      );

      final routine = hive.findStoredTask('qa-task-030')!;
      expect(
        await hive.setRecurringTaskEnabledByReference(routine, false),
        isTrue,
      );
      expect(hive.findStoredTask(routine.id)?.routineEnabled, isFalse);
      expect(
        await hive.setRecurringTaskEnabledByReference(routine, true),
        isTrue,
      );
      expect(hive.findStoredTask(routine.id)?.routineEnabled, isTrue);

      final journey = JourneyEntry(
        id: 'qa-crud-journey',
        date: anchor,
        type: 'Reflection',
        title: 'Reviewed the sample release',
        description: 'QA record.',
        colorValue: 0xFF1E88E5,
      );
      await hive.saveJourneyEntry(journey);
      expect(
        hive.getAllJourneyEntries().any((entry) => entry.id == journey.id),
        isTrue,
      );
      await hive.deleteJourneyEntry(journey.id);
      expect(
        hive.getAllJourneyEntries().any((entry) => entry.id == journey.id),
        isFalse,
      );

      final motto = MotivationMotto(
        id: 'qa-crud-motto',
        title: 'Check results',
        quote: 'Confirm the outcome.',
        createdAt: anchor,
      );
      await hive.saveMotivationMotto(motto);
      expect(
        hive.getMotivationMottos().any((entry) => entry.id == motto.id),
        isTrue,
      );
      await hive.deleteMotivationMotto(motto.id);
      expect(
        hive.getMotivationMottos().any((entry) => entry.id == motto.id),
        isFalse,
      );

      await hive.setStartScreen(2);
      await hive.setDashboardPalette(DashboardPaletteType.arcticBlue);
      await Hive.close();
      await hive.init();
      expect(hive.getStartScreen(), 2);
      expect(hive.getDashboardPalette(), DashboardPaletteType.arcticBlue);
      expect(hive.cloudSyncAvailable, isFalse);
      inventory['independent_crud_check'] = 'Task and Journal CRUD, instruction choices, routines, Journey, mottos, settings and reopen verified';
      File('${staging.path}/inventory.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(inventory),
      );
    },
  );
}

extension on TestFlutterView {
  Future<void> resetForQa() async {
    physicalSize = const Size(1280, 900);
    devicePixelRatio = 1;
    addTearDown(resetPhysicalSize);
    addTearDown(resetDevicePixelRatio);
  }
}
