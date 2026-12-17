import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/models/instruction.dart';

void main() {
  final day = DateTime(2026, 11, 2);

  test('instruction round-trip preserves archived state and nested selections',
      () {
    const option = InstructionOption(
      id: 'approval',
      name: 'Legal approval',
      bonusPoints: 20,
      pointsEarned: 5,
      emoji: '✅',
      description: 'Require written approval',
      imagePaths: ['first.png', 'second.png'],
      coverImagePath: 'second.png',
      linkUrl: ' https://example.test/approval ',
      linkUrls: [
        'https://example.test/approval',
        '',
        ' https://example.test/review '
      ],
    );
    final source = InstructionRule(
      id: 'instruction-with-attachments',
      name: 'Publish Release',
      createdAt: day,
      linkedTask: InstructionRule.encodeLinks([
        ' Triage and Ship ',
        'Review Status',
        '',
        'review    status',
      ]),
      linkedPhase: 'Release',
      options: const [option],
      imagePaths: const ['rule.png', 'cover.png'],
      coverImagePath: 'cover.png',
      archived: true,
      history: [
        InstructionHistoryEntry(
          date: day,
          status: InstructionHistoryEntry.statusFollowed,
          bonusPoints: 20,
          selectedOptions: const [option],
        )
      ],
    );
    final restored = InstructionRule.fromStorageList(source.toStorageList());
    expect(restored.linkedTasks, ['Triage and Ship', 'Review Status']);
    expect(restored.linkedPhases, ['Release']);
    expect(restored.activeCoverImage, 'cover.png');
    expect(restored.archived, isTrue);
    expect(restored.options.single.displayLabel, '✅ Legal approval');
    expect(restored.options.single.activeCoverImage, 'second.png');
    expect(restored.options.single.hasLink, isTrue);
    expect(restored.options.single.effectiveLinks,
        ['https://example.test/approval', 'https://example.test/review']);
    expect(restored.history.single.selectionSummary, '✅ Legal approval');
    expect(restored.history.single.progressEmoji(1), '🤩');
    final updated = restored.copyWith(
      linkedTask: '',
      linkedPhase: '',
      coverImagePath: '',
      enabled: false,
    );
    expect(updated.isStandalone, isTrue);
    expect(updated.activeCoverImage, 'rule.png');
    expect(updated.id, restored.id);
    expect(updated.history, restored.history);
  });

  test('older short records and invalid optional fields have safe defaults',
      () {
    final missing = InstructionRule.fromStorageList(['short-record']);
    expect(missing.name, 'Instruction');
    expect(missing.isStandalone, isTrue);
    expect(missing.repeatType, InstructionRule.repeatDaily);
    expect(missing.bonusPoints, 20);
    expect(missing.pointsEarned, 5);
    expect(missing.history, isEmpty);
    expect(missing.options, isEmpty);
    expect(missing.activeCoverImage, isEmpty);
    expect(missing.enabled, isTrue);

    final missed = InstructionHistoryEntry.fromStorageList([
      day.toIso8601String(),
      'Missed',
      'unknown',
      'not a number',
      '',
      'half',
      'Half',
      '3.5',
      'km',
    ]);
    expect(missed.followed, isFalse);
    expect(missed.bonusPoints, 0);
    expect(missed.pointsEarned, 0);
    expect(missed.selectedPercentage(0), 0);
    expect(missed.progressEmoji(0), '😞');
    expect(missed.levelSummary, 'Half - 3.5 km');
    final level = InstructionLevel.fromStorageList(['long', 'Long', 6, 'km']);
    expect(level.displayLabel, 'Long - 6 km');
    expect(
        InstructionLevel.fromStorageList(level.toStorageList()).toStorageList(),
        level.toStorageList());
  });
}
