import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/services/hive_service.dart';

void main() {
  final storage = HiveService.instance;
  late Directory directory;

  setUp(() async {
    directory =
        await Directory.systemTemp.createTemp('instruction_recurrence_');
    Hive.init(directory.path);
    await storage.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  final periods = [
    (
      InstructionRule.repeatWeekly,
      DateTime(2024, 12, 29),
      DateTime(2025, 1, 5),
      DateTime(2024, 12, 23),
      DateTime(2024, 12, 30),
      DateTime(2025, 1, 6),
    ),
    (
      InstructionRule.repeatMonthly,
      DateTime(2024, 12, 31),
      DateTime(2025, 1, 31),
      DateTime(2024, 12),
      DateTime(2025),
      DateTime(2025, 2),
    ),
    (
      InstructionRule.repeatYearly,
      DateTime(2024, 2, 29),
      DateTime(2025, 12, 31),
      DateTime(2024),
      DateTime(2025),
      DateTime(2026),
    ),
  ];

  for (final (repeat, first, second, firstPeriod, secondPeriod, next)
      in periods) {
    test('$repeat instruction keeps adjacent occurrences across year rollover',
        () async {
      var rule = InstructionRule(
        id: 'recurring-instruction',
        name: 'Review priorities',
        repeatType: repeat,
        createdAt: firstPeriod,
      );
      const option = InstructionOption(
        id: 'review',
        name: 'Completed review',
        bonusPoints: 12,
        pointsEarned: 3,
      );
      await storage.saveInstruction(rule);
      for (final date in [first, second]) {
        await storage.updateInstructionStatus(
          rule,
          date,
          InstructionHistoryEntry.statusFollowed,
          option: option,
        );
        rule = storage.getInstructions().single;
      }
      expect(
          rule.history.map((entry) => entry.date), [firstPeriod, secondPeriod]);
      expect(storage.instructionEntryForDate(rule, first)?.bonusPoints, 12);
      expect(storage.instructionEntryForDate(rule, secondPeriod)?.followed,
          isTrue);
      expect(storage.instructionEntryForDate(rule, next), isNull);
      expect(storage.instructionCurrentStreak(rule, second), 2);
      expect(storage.instructionCurrentStreak(rule, next), 2);
      expect(storage.instructionBestStreak(rule), 2);

      await storage.updateInstructionStatus(
        rule,
        secondPeriod,
        InstructionHistoryEntry.statusMissed,
        option: option,
      );
      rule = storage.getInstructions().single;
      expect(
          rule.history.map((entry) => entry.date), [firstPeriod, secondPeriod]);
      expect(rule.history.last.missed, isTrue);
      expect(rule.history.last.selectedOptions, isEmpty);
      expect(storage.instructionBonusForDate(first), 12);
      expect(storage.instructionBonusForDate(second), 0);
      expect(storage.instructionCurrentStreak(rule, next), 0);
      expect(storage.instructionBestStreak(rule), 1);
    });
  }

  test(
      'one-time rule reuses its first day and is removed from bonus when disabled',
      () async {
    final original = DateTime(2024, 2, 29);
    final later = DateTime(2025, 3);
    final rule = InstructionRule(
      id: 'one-time-instruction',
      name: 'Initial check',
      repeatType: InstructionRule.repeatOneTime,
      createdAt: original,
    );
    const level = InstructionLevel(
      id: 'initial',
      name: 'Initial level',
      target: 2,
      unit: 'steps',
      bonusPoints: 5,
      pointsEarned: 1,
    );
    await storage.saveInstruction(rule);
    await storage.updateInstructionStatus(
      rule,
      later,
      InstructionHistoryEntry.statusFollowed,
      level: level,
    );
    final updated = storage.getStandaloneInstructions().single;
    expect(updated.history.single.date, original);
    expect(updated.history.single.levelSummary, 'Initial level - 2 steps');
    expect(storage.instructionBestStreak(updated), 1);
    expect(storage.instructionBonusForDate(original, standaloneOnly: true), 5);
    await storage.setInstructionEnabled(updated, false);
    final disabled = storage.getInstructions().single;
    expect(disabled.history.single.followed, isTrue);
    expect(storage.instructionCurrentStreak(disabled, original), 0);
    expect(storage.instructionBonusForDate(original), 0);
  });

  test('archived instruction stays hidden after the Hive box reopens',
      () async {
    final day = DateTime(2024, 2, 29);
    await storage.saveInstruction(InstructionRule(
      id: 'archived',
      name: 'Old Review',
      createdAt: day,
      history: [
        InstructionHistoryEntry(
          date: day,
          status: InstructionHistoryEntry.statusFollowed,
          bonusPoints: 12,
        )
      ],
    ));
    await storage.saveInstruction(InstructionRule(
      id: 'keep',
      name: 'Current Review',
      createdAt: day,
    ));
    expect(storage.instructionBonusForDate(day), 12);
    final archived = storage.getInstructions().singleWhere(
          (rule) => rule.id == 'archived',
        );
    await storage.setInstructionEnabled(archived, false);
    final disabled = storage.getInstructions().singleWhere(
          (rule) => rule.id == archived.id,
        );
    expect(disabled.history.single.bonusPoints, 12);
    expect(storage.instructionBonusForDate(day), 0);
    await storage.setInstructionEnabled(disabled, true);
    expect(storage.instructionBonusForDate(day), 12);
    await storage.deleteInstruction('archived');
    await Hive.close();
    Hive.init(directory.path);
    await storage.init();
    expect(storage.getInstructions().single.id, 'keep');
    expect(storage.instructionBonusForDate(day), 0);
  });
}
