import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/constants/dashboard_themes.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/journey_entry.dart';
import 'package:momentum/models/motivation_motto.dart';
import 'package:momentum/models/reward_money.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/hive_migration_backup.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/local_recovery.dart';

const _boxName = 'local_data_regression';
final _day = DateTime(2024, 3, 4);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HiveService store;
  late Directory directory;
  Box<List> box() => Hive.box<List>(_boxName);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('momentum-local-test-');
    Hive.init(directory.path);
    store = HiveService.forTesting(
      boxName: _boxName,
      apiBaseUrl: '',
      webSocketUrl: '',
    );
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
  });

  Future<void> restart() async {
    await box().close();
    await store.init();
  }

  group('Local database migration and recovery', () {
    for (final invalidVersion in <List>[
      [],
      ['unreadable'],
      [-1]
    ]) {
      test('invalid schema $invalidVersion closes without writing', () async {
        final raw = await Hive.openBox<List>(_boxName);
        final original = File(raw.path!);
        await raw.put('__meta_schema_version__', invalidVersion);
        await raw.put('__meta_categories__', ['Archived category']);
        await raw.close();
        final before = await original.readAsBytes();

        await expectLater(store.init(), throwsA(isA<HiveMigrationException>()));

        expect(Hive.isBoxOpen(_boxName), isFalse);
        expect(await original.readAsBytes(), before);
        expect(
          await directory
              .list()
              .where((file) => file.path.endsWith('.backup'))
              .isEmpty,
          isTrue,
        );
      });
    }

    test('string schema can finish an upgrade while keeping its first backup',
        () async {
      final raw = await Hive.openBox<List>(_boxName);
      final original = File(raw.path!);
      await raw.put('__meta_schema_version__', ['4']);
      await raw.put('__meta_categories__', ['Archived category']);
      await raw.flush();
      final backup = File('${original.path}.before-schema-4.backup');
      await original.copy(backup.path);
      final backupBytes = await backup.readAsBytes();
      await raw.put('__meta_delegates__', ['Retained write after the backup']);
      await raw.close();
      final currentBytes = await original.readAsBytes();
      final currentDigest = sha256.convert(currentBytes).toString();

      await store.init();
      await restart();

      expect(box().get('__meta_schema_version__'), [5]);
      expect(store.getCategories(), contains('Archived category'));
      expect(store.getDelegates(), ['Retained write after the backup']);
      expect(await backup.readAsBytes(), backupBytes);
      expect(await File('${backup.path}.sha256').exists(), isFalse);
      final verifiedSnapshot = File('${backup.path}.$currentDigest');
      expect(await verifiedSnapshot.readAsBytes(), currentBytes);
      expect(
          (await File('${verifiedSnapshot.path}.sha256').readAsString()).trim(),
          currentDigest);
    });

    test('failed backup blocks migration and startup can be retried', () async {
      final raw = await Hive.openBox<List>(_boxName);
      final original = File(raw.path!);
      final backup = File('${original.path}.before-schema-4.backup');
      final obstruction = Directory('${backup.path}.pending');
      await raw.put('__meta_schema_version__', [4]);
      await raw.put('__meta_categories__', ['Waiting for recovery']);
      await raw.close();
      final before = await original.readAsBytes();
      await obstruction.create();

      await expectLater(store.init(), throwsA(isA<HiveMigrationException>()));
      expect(Hive.isBoxOpen(_boxName), isFalse);
      expect(await original.readAsBytes(), before);
      expect(await backup.exists(), isFalse);

      await obstruction.delete();
      await store.init();
      expect(box().get('__meta_schema_version__'), [5]);
      expect(store.getCategories(), contains('Waiting for recovery'));
      expect(await backup.readAsBytes(), before);
    });

    test('startup replays a partially applied reward transaction once',
        () async {
      await store.init();
      final goal = RewardGoal(
        id: 'emergency-fund',
        name: 'Emergency fund',
        targetAmountRupees: 10,
        savedAmountRupees: 4,
        createdAt: _day,
      );
      final ledger = RewardLedgerEntry(
        id: 'first-funding',
        date: _day,
        type: RewardLedgerEntry.typeGoalFunding,
        amountRupees: 4,
        reason: 'Added to reward goal',
        goalId: goal.id,
        goalName: goal.name,
      );
      const pendingKey = '__meta_pending_reward_funding__';
      const goalKey = '__reward_goal__emergency-fund';
      const ledgerKey = '__reward_ledger__first-funding';
      await box().put(pendingKey,
          [goalKey, goal.toStorageList(), ledgerKey, ledger.toStorageList()]);
      // The app lost power after writing the ledger row.
      await box().put(ledgerKey, ledger.toStorageList());

      await restart();
      await restart();

      expect(store.getRewardGoals().single.savedAmountRupees, 4);
      expect(
          store.getRewardLedgerEntries().map((entry) => entry.id), [ledger.id]);
      expect(store.getRewardMoneySummary().goalFundedRupees, 4);
      expect(box().containsKey(pendingKey), isFalse);
    });

    test(
        'dirty journal data refreshes snapshots and daily summaries on startup',
        () async {
      await store.init();
      final entry = JournalEntry(
        date: _day,
        mood: 'Happy',
        reflection: 'Recovered after an interrupted save',
        completedTasks: 1,
        totalTasks: 1,
        productivityScore: 20,
      );
      await box().putAll({
        '__journal__2024-03-04': entry.toStorageList(),
        HiveService.dirtyProductivityKey('2024-03-04'): const [],
      });
      await restart();
      expect(store.getJournalEntryForDate(_day)?.reflection, entry.reflection);
      expect(store.getProductivitySnapshotForDate(_day).completedTasks, 1);
      expect(
        store.getAllJourneyEntries().where((event) => event.isAutoDailySummary),
        hasLength(1),
      );
      expect(box().containsKey(HiveService.dirtyProductivityKey('2024-03-04')),
          isFalse);

      await store.deleteJournalEntry(_day);
      await restart();
      expect(store.getJournalEntryForDate(_day), isNull);
      expect(store.getProductivitySnapshotForDate(_day).completedTasks, 0);
      expect(store.getAllJourneyEntries(), isEmpty);
    });
  });

  group('Instruction history', () {
    const choice = InstructionOption(
      id: 'walk',
      name: 'Walk',
      bonusPoints: 8,
      pointsEarned: 3,
    );
    const otherChoice = InstructionOption(
      id: 'stretch',
      name: 'Stretch',
      bonusPoints: 5,
      pointsEarned: 2,
    );

    for (final cadence in [
      (
        label: InstructionRule.repeatDaily,
        dates: [DateTime(2024, 3, 4, 23), DateTime(2024, 3, 5, 1)],
        occurrences: [DateTime(2024, 3, 4), DateTime(2024, 3, 5)],
        gap: DateTime(2024, 3, 9),
      ),
      (
        label: InstructionRule.repeatWeekly,
        dates: [DateTime(2024, 3, 10, 23), DateTime(2024, 3, 17, 1)],
        occurrences: [DateTime(2024, 3, 4), DateTime(2024, 3, 11)],
        gap: DateTime(2024, 4, 1),
      ),
      (
        label: InstructionRule.repeatMonthly,
        dates: [DateTime(2024, 2, 29, 23), DateTime(2024, 3, 31, 1)],
        occurrences: [DateTime(2024, 2), DateTime(2024, 3)],
        gap: DateTime(2024, 6, 1),
      ),
      (
        label: InstructionRule.repeatYearly,
        dates: [DateTime(2023, 12, 31, 23), DateTime(2024, 1, 1, 1)],
        occurrences: [DateTime(2023), DateTime(2024)],
        gap: DateTime(2027),
      ),
    ]) {
      test('${cadence.label} activity groups entries and preserves streaks',
          () async {
        await store.init();
        var rule = InstructionRule(
          id: 'rule',
          name: 'Exercise',
          repeatType: cadence.label,
          createdAt: cadence.occurrences.first,
          options: [choice, otherChoice],
        );
        await store.updateInstructionStatus(
          rule,
          cadence.dates.first,
          InstructionHistoryEntry.statusFollowed,
          option: choice,
        );
        rule = store.getInstructions().single;
        await store.updateInstructionStatus(
          rule,
          cadence.dates.last,
          InstructionHistoryEntry.statusFollowed,
          options: [choice, otherChoice],
          note: '  Both done  ',
        );
        await restart();
        rule = store.getInstructions().single;
        expect(rule.history.map((entry) => entry.date), cadence.occurrences);
        final last = store.instructionEntryForDate(rule, cadence.dates.last)!;
        expect(last.bonusPoints, 13);
        expect(last.pointsEarned, 5);
        expect(last.note, 'Both done');
        expect(
            last.selectedOptions.map((item) => item.id), ['walk', 'stretch']);
        expect(store.instructionCurrentStreak(rule, cadence.dates.last), 2);
        expect(store.instructionCurrentStreak(rule, cadence.gap), 0);
        expect(store.instructionBestStreak(rule), 2);
        expect(store.instructionBonusForDate(cadence.dates.last), 13);
        expect(
          store
              .getProductivitySnapshotForDate(cadence.occurrences.last)
              .timingBonusPoints,
          13,
        );

        await store.updateInstructionStatus(
          rule,
          cadence.dates.last,
          InstructionHistoryEntry.statusMissed,
          options: [choice, otherChoice],
        );
        rule = store.getInstructions().single;
        expect(rule.history, hasLength(2));
        expect(rule.history.last.missed, isTrue);
        expect(rule.history.last.selectedOptions, isEmpty);
        expect(store.instructionBonusForDate(cadence.dates.last), 0);
        expect(store.instructionBestStreak(rule), 1);
      });
    }

    test('one-time bonuses use creation date and archived rules stay hidden',
        () async {
      await store.init();
      const level = InstructionLevel(
        id: 'level',
        name: 'Long',
        target: 2.5,
        unit: 'km',
        bonusPoints: 21,
        pointsEarned: 7,
      );
      final standalone = InstructionRule(
        id: 'a',
        name: 'Stretch',
        createdAt: _day,
        repeatType: InstructionRule.repeatOneTime,
        levels: [level],
      );
      final linked = InstructionRule(
        id: 'b',
        name: 'Check form',
        createdAt: _day,
        linkedTask: 'Run',
        streakTracking: false,
      );
      await store.updateInstructionStatus(
        standalone,
        DateTime(2024, 3, 30),
        InstructionHistoryEntry.statusFollowed,
        level: level,
      );
      await store.updateInstructionStatus(
        linked,
        _day,
        InstructionHistoryEntry.statusFollowed,
        option: choice,
      );
      expect(store.getInstructions().map((rule) => rule.id), ['b', 'a']);
      final once = store.getStandaloneInstructions().single;
      final recorded = store.instructionEntryForDate(once, _day)!;
      expect(recorded.date, _day);
      expect(recorded.levelSummary, 'Long - 2.5 km');
      expect(once.levels.single.displayLabel, 'Long - 2.5 km');
      expect(store.instructionBestStreak(once), 1);
      expect(store.instructionBonusForDate(_day), 29);
      expect(store.instructionBonusForDate(_day, standaloneOnly: true), 21);
      final taskRule = store.getTaskLinkedInstructions().single;
      expect(taskRule.isLinkedToTask('  RUN '), isTrue);
      expect(store.instructionCurrentStreak(taskRule, _day), 0);

      await store.setInstructionEnabled(taskRule, false);
      expect(store.getInstructions().map((rule) => rule.id), ['a', 'b']);
      expect(store.instructionBonusForDate(_day), 21);
      await store.deleteInstruction(once.id);
      await store.deleteInstruction('missing-id');
      await restart();
      expect(store.getStandaloneInstructions(), isEmpty);
      expect(store.getInstructions().single.enabled, isFalse);
    });
  });

  test('pausing a recurring series preserves completion and isolates namesakes',
      () async {
    await store.init();
    final completedDay = DateTime.now().subtract(const Duration(days: 4));
    final completed = Task(
      id: 'series',
      task: 'Walk',
      dueDate: completedDay,
      repeatTask: true,
      repeatFrequency: 'Daily',
      status: 'Completed',
      done: true,
    );
    final other = Task(
      id: 'other-series',
      task: completed.task,
      dueDate: completedDay,
      repeatTask: true,
      repeatFrequency: 'Daily',
    );
    await store.addTask(completedDay, completed);
    await store.addTask(completedDay, other);
    expect(await store.setRecurringTaskEnabledByReference(completed, false),
        isTrue);
    var history = store.getMasterTaskOccurrencesForDate(completedDay);
    expect(history.map((task) => task.id), [other.id]);
    history = store.getMasterTaskOccurrencesForDate(completedDay,
        includeDisabled: true);
    expect(history.singleWhere((task) => task.id == completed.id).done, isTrue);

    expect(await store.setRecurringTaskEnabledByReference(completed, true),
        isTrue);
    expect(await store.setRecurringTaskEnabledByReference(completed, true),
        isTrue);
    await restart();
    final today = DateTime.now();
    final current = store
        .getTasksForDate(today)
        .where(
            (task) => task.recurringSeriesKey == completed.recurringSeriesKey)
        .single;
    expect(current.id, startsWith('${completed.id}:occ:'));
    expect(current.routineEnabled, isTrue);
    expect(current.done, isFalse);
    expect(
      store
          .getTasksForDate(completedDay)
          .singleWhere((task) => task.id == completed.id)
          .done,
      isTrue,
    );
    expect(
        await store.setRecurringTaskEnabledByReference(
          completed.copyWith(repeatTask: false),
          true,
        ),
        isFalse);
  });

  test(
      'manual journal drafts and journey entries persist and delete independently',
      () async {
    await store.init();
    final tomorrow = DateTime(2024, 3, 5);
    await store.saveJournalDraft(_day, 'Draft today', 'Happy');
    await store.saveJournalDraft(tomorrow, 'Draft tomorrow', 'Sad');
    final event = JourneyEntry(
      id: 'event',
      date: _day,
      type: 'Reflection',
      title: 'Release',
      description: 'Recorded manually',
      colorValue: 0xff112233,
    );
    await store.saveJourneyEntry(event);
    await restart();
    expect(
        store.getJournalDraft(_day), {'text': 'Draft today', 'mood': 'Happy'});
    expect(store.getAllJourneyEntries().any((entry) => entry.id == event.id),
        isTrue);
    await store.clearJournalDraft(_day);
    await store.deleteJourneyEntry(event.id);
    await store.deleteJourneyEntry('already-deleted');
    expect(store.getJournalDraft(_day), isNull);
    expect(store.getJournalDraft(tomorrow)?['text'], 'Draft tomorrow');
    expect(store.getAllJourneyEntries().where((entry) => entry.id == event.id),
        isEmpty);
  });

  test('a February 29 yearly routine skips intervening years', () async {
    await store.init();
    final leapDay = DateTime(2024, 2, 29);
    final anniversary = Task(
      id: 'leap-routine',
      task: 'Leap-year review',
      dueDate: leapDay,
      repeatTask: true,
      repeatFrequency: 'Yearly',
    );
    await store.addTask(leapDay, anniversary);
    expect(
        store.getMasterTaskOccurrencesForDate(DateTime(2024, 2, 28)), isEmpty);
    expect(
        store.getMasterTaskOccurrencesForDate(DateTime(2025, 2, 28)), isEmpty);
    expect(
        store.getMasterTaskOccurrencesForDate(DateTime(2025, 3, 1)), isEmpty);
    final nextLeapDay = DateTime(2028, 2, 29);
    final projection =
        store.getMasterTaskOccurrencesForDate(nextLeapDay).single;
    expect(projection.dueDate, nextLeapDay);
    expect(projection.done, isFalse);
    expect(
        store.getTasksForDate(nextLeapDay).where(
            (task) => task.repeatTask && !store.isDailyJournalTask(task)),
        isEmpty);

    await store.setTaskOccurrenceCompleted(anniversary, leapDay, true);
    await restart();
    final persisted = store.getMasterTaskOccurrencesForDate(nextLeapDay).single;
    expect(persisted.id, projection.id);
    expect(persisted.recurringSeriesId, anniversary.recurringSeriesId);
    expect(persisted.done, isFalse);
  });

  test('cross-midnight routine bonuses include both edges and survive reload',
      () async {
    await store.init();
    const window = '⏰ Schedule Start: 22:30\n'
        '⏰ Schedule End: 00:15\n'
        '⏰ Schedule Bonus: 12 points';
    final schedules = [
      (
        name: 'Before',
        hour: 22,
        minute: 29,
        bonus: 0,
        description: window,
        start: 1350
      ),
      (
        name: 'Start',
        hour: 22,
        minute: 30,
        bonus: 12,
        description: window,
        start: 1350
      ),
      (
        name: 'End',
        hour: 0,
        minute: 15,
        bonus: 12,
        description: window,
        start: 1350
      ),
      (
        name: 'After',
        hour: 0,
        minute: 16,
        bonus: 0,
        description: window,
        start: 1350
      ),
      (
        name: 'Legacy around midnight',
        hour: 0,
        minute: 5,
        bonus: 20,
        description: '⏰ Scheduled: 00:00',
        start: 1425
      ),
      (
        name: 'Malformed legacy',
        hour: 0,
        minute: 0,
        bonus: 0,
        description: '⏰ Scheduled: 24:00',
        start: 420
      ),
    ];
    for (final entry in schedules) {
      final routine = Task(
        task: entry.name,
        description: entry.description,
        dueDate: DateTime(2024, 3, 4, entry.hour, entry.minute),
        done: true,
        status: 'Completed',
        repeatTask: true,
        hourSlot: 7,
        estimatedMinutes: 60,
      );
      await store.addTask(_day, routine);
      expect(store.getTaskScheduledStartMinutes(routine), entry.start);
    }
    await restart();
    final snapshot = store.getProductivitySnapshotForDate(_day);
    expect(snapshot.routineCompletions, 6);
    expect(snapshot.timingBonusPoints, 44);
    expect(snapshot.basePoints, 60);
    expect(snapshot.totalPoints, 104);
    expect(
      {
        for (final event in snapshot.pointEvents)
          event.title: event.timingBonusPoints,
      },
      {for (final entry in schedules) '${entry.name} Completed': entry.bonus},
    );
    expect(
        snapshot.pointEvents
            .where((event) => event.timingBonusPoints > 0)
            .map((event) => event.pointsBonus),
        unorderedEquals([3, 3, 5]));
  });

  test('mixed task and nested phase scoring survives a persisted snapshot',
      () async {
    await store.init();
    await box().put('2024-03-04', [
      Task(
        task: 'Ordinary',
        dueDate: _day,
        status: ' Completed ',
        important: true,
        estimatedMinutes: 15,
      ),
      Task(
        task: 'Project',
        dueDate: _day,
        done: true,
        steps: [
          TaskStep(id: 'parent', name: 'Group', status: 'Completed'),
          TaskStep(
            name: 'Leaf',
            parentId: 'parent',
            status: 'Completed',
            urgent: true,
            actualMinutes: 27,
          ),
          TaskStep(name: 'Open', parentId: 'parent', important: true),
        ],
      ),
    ]);
    final snapshot = await store.recalculateProductivitySnapshotForDate(_day);
    expect(snapshot.completedTasks, 2);
    expect(snapshot.projectPhasesCompleted, 1);
    expect(snapshot.basePoints, 43);
    expect(snapshot.importantHours, 0.25);
    expect(snapshot.urgentHours, 0.45);
    expect(snapshot.neitherHours, 0);
    expect(snapshot.completedTaskNames, ['Ordinary', 'Project (1/2 phases)']);
    expect(snapshot.pointEvents.map((event) => event.basePoints), [20, 23]);

    await restart();
    expect(store.getProductivitySnapshotForDate(_day).toStorageList(),
        snapshot.toStorageList());
  });

  test('reward withdrawals serialize at the exact available-balance boundary',
      () async {
    await store.init();
    await store.addTask(
      _day,
      Task(
          task: 'Earn reward',
          dueDate: _day,
          urgent: true,
          important: true,
          estimatedMinutes: 60,
          done: true,
          status: 'Completed'),
    );
    expect(store.getRewardMoneySummary().availableRupees, 10);
    await expectLater(
      store.withdrawRewardMoney(amountRupees: 0, reason: 'Check zero'),
      throwsArgumentError,
    );
    final first = store.withdrawRewardMoney(
      amountRupees: 10,
      reason: '   ',
      note: '  Full balance ',
      date: _day,
    );
    final excess = expectLater(
      store.withdrawRewardMoney(amountRupees: 1, reason: 'Must be rejected'),
      throwsArgumentError,
    );
    await first;
    await excess;
    await restart();

    final summary = store.getRewardMoneySummary();
    expect(summary.availableRupees, 0);
    expect(summary.withdrawnRupees, 10);
    expect(summary.ledger.single.balanceAfter, 0);
    expect(summary.ledger.single.reason, 'Reward used');
    expect(summary.ledger.single.note, 'Full balance');
  });

  test('profile migration preserves legacy username and photo history',
      () async {
    await store.init();
    await box().put('__meta_username__', [' Legacy name ']);
    expect(store.getUsername(), 'Legacy name');
    final initial = store.getUserProfile();
    await store.saveUserProfile(initial.copyWith(
      fullName: ' ',
      nickname: ' Rae ',
      bio: ' Hello ',
      occupation: ' Engineer ',
      favoriteTheme: 'dark',
      avatarBorderStyle: '',
      profilePhotoPath: ' old.jpg ',
    ));
    await store.saveUserProfile(store.getUserProfile().copyWith(
          profilePhotoPath: 'new.jpg',
        ));
    await store.removeProfilePhoto();
    await store.setUsername('  Rae Nguyen ');
    await store.setUsername('    ');
    await restart();
    final profile = store.getUserProfile();
    expect(store.getUsername(), 'Rae Nguyen');
    expect(profile.nickname, 'Rae');
    expect(profile.bio, 'Hello');
    expect(profile.occupation, 'Engineer');
    expect(profile.profilePhotoPath, isEmpty);
    expect(profile.photoHistory, ['new.jpg', 'old.jpg']);
    expect(profile.avatarBorderStyle, 'Silver');
    expect(store.getDashboardTheme(), DashboardThemeType.dark);
    final changes = store
        .getAllJourneyEntries()
        .where((entry) => entry.type == 'Profile update')
        .map((entry) => entry.description)
        .join('\n');
    expect(changes, contains('Changed bio'));
    expect(changes, contains('Removed profile picture'));
    expect(changes, contains('Updated profile identity'));
  });

  test(
      'category and delegate inputs are trimmed and deduplicated after restart',
      () async {
    await store.init();
    for (final category in [
      ' ',
      ' work ',
      ' Field testing ',
      'field testing'
    ]) {
      await store.addCategory(category);
    }
    for (final delegate in [' ', ' Ari ', 'ari', 'Jo']) {
      await store.addDelegate(delegate);
    }
    await restart();
    final categories = store.getCategories();
    expect(categories.where((name) => name.toLowerCase() == 'work'), ['Work']);
    expect(categories.where((name) => name.toLowerCase() == 'field testing'),
        ['Field testing']);
    expect(store.getDelegates(), ['Ari', 'Jo']);
  });

  test('motto priorities and rotation survive a restart', () async {
    await store.init();
    final one = MotivationMotto(id: 'one', quote: 'One', createdAt: _day);
    final two = MotivationMotto(
      id: 'two',
      quote: 'Two',
      createdAt: DateTime(2024, 3, 5),
    );
    expect(store.getFeaturedMotivationMotto(), isNull);
    expect(store.getNextMotivationMotto(), isNull);
    await store.saveMotivationMotto(one);
    await store.saveMotivationMotto(two);
    await store.setMotivationMottoFlag(one.id, favorite: true);
    expect(store.getFeaturedMotivationMotto()?.id, one.id);
    await store.setMotivationMottoFlag(two.id, pinned: true);
    expect(store.getFeaturedMotivationMotto()?.id, two.id);
    await store.setMotivationMottoFlag(one.id, todaysMotto: true);
    expect(store.getFeaturedMotivationMotto()?.id, one.id);
    await store.setMotivationMottoFlag(two.id, todaysMotto: true);
    expect(
        store
            .getMotivationMottos()
            .where((motto) => motto.todaysMotto)
            .map((motto) => motto.id),
        [two.id]);
    await store.markMotivationMottoShown(two.id);
    await store.saveMotivationMotto(
      store.getMotivationMottos().first.copyWith(quote: 'Updated two'),
    );
    await restart();
    expect(store.getFeaturedMotivationMotto()?.quote, 'Updated two');
    expect(store.getFeaturedMotivationMotto()?.showCount, 1);
    expect(store.getNextMotivationMotto()?.id, one.id);
    await store.setMotivationMottoFlag(one.id, enabled: false);
    expect(store.getNextMotivationMotto(excludeId: two.id)?.id, two.id);
    await store.deleteMotivationMotto(two.id);
    expect(store.getFeaturedMotivationMotto(), isNull);
  });

  test(
      'local write recovery distinguishes storage, stale data, and session changes',
      () {
    final storageFull = FileSystemException(
      'cannot write',
      'private-path',
      OSError('full', Platform.isWindows ? 112 : 28),
    );
    expect(localWriteMessage(storageFull, 'Fallback'), storageFullMessage);
    expect(
        localWriteMessage(
            const FileSystemException('cannot write'), 'Fallback'),
        'Fallback');
    expect(localWriteMessage(StaleTaskReference(), 'Fallback'),
        contains('latest task'));
    expect(localWriteMessage(FocusSessionChanged(), 'Fallback'),
        contains('reopen Focus'));
    expect(localWriteMessage(StateError('unknown'), 'Fallback'), 'Fallback');
  });
}
