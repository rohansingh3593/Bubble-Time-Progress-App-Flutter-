import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/models/instruction.dart';

void main() {
  test('legacy history keeps a selected option before the multi-select field',
      () {
    final old = InstructionHistoryEntry.fromStorageList([
      '2024-02-29T00:00:00',
      InstructionHistoryEntry.statusFollowed,
      '12',
      '3',
      'Legacy note',
      '',
      '',
      '0',
      '',
      'old-option',
      'Read',
      '📖',
    ]);
    expect(old.date, DateTime(2024, 2, 29));
    expect(old.followed, isTrue);
    expect(old.bonusPoints, 12);
    expect(old.pointsEarned, 3);
    expect(old.selectedOptions, isEmpty);
    expect(old.selectedOptionCount, 1);
    expect(old.selectedPercentage(4), 25);
    expect(old.selectedPercentage(0), 0);
    expect(old.selectionSummary, '📖 Read');

    final current =
        InstructionHistoryEntry.fromStorageList(old.toStorageList());
    expect(current.optionId, 'old-option');
    expect(current.selectionSummary, old.selectionSummary);
    expect(current.selectedPercentage(4), 25);
  });

  test('legacy comma-separated task links normalize casing and whitespace', () {
    const legacy = ' Walk dog, WALK  DOG, , Feed cat, ';
    final storage = ['old-rule', 'Pet care', '', legacy];
    final rule = InstructionRule.fromStorageList(storage);
    expect(rule.linkedTasks, ['Walk dog', 'Feed cat']);
    expect(rule.linkedPhases, isEmpty);
    expect(rule.isTaskLinked, isTrue);
    expect(rule.isStandalone, isFalse);
    expect(rule.isLinkedToTask('walk    dog'), isTrue);
    expect(rule.isLinkedToTask('walk'), isFalse);
    expect(rule.isLinkedToTask(' '), isFalse);
    expect(rule.enabled, isTrue);

    final links =
        InstructionRule.encodeLinks(['', ' Groom, dry ', 'groom, dry']);
    final updated = rule.copyWith(linkedTask: '$links|||Feed cat');
    final restored = InstructionRule.fromStorageList(updated.toStorageList());
    expect(restored.linkedTasks, ['Groom, dry', 'Feed cat']);
  });

  test('legacy option media combines old and new fields without duplicates',
      () {
    final option = InstructionOption.fromStorageList([
      'legacy-option',
      'Stretch',
      '15',
      '3',
      '',
      'A recorded activity',
      ['photo.jpg', '  '],
      '',
      ' https://example.test/guide ',
      ['https://example.test/guide', '', 'https://example.test/video'],
    ]);

    expect(option.displayLabel, 'Stretch');
    expect(option.imagePaths, ['photo.jpg']);
    expect(option.activeCoverImage, 'photo.jpg');
    expect(option.hasLink, isTrue);
    expect(option.effectiveLinks, [
      'https://example.test/guide',
      'https://example.test/video',
    ]);
    expect(option.bonusPoints, 15);
    expect(option.pointsEarned, 3);
  });
}
