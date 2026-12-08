import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/models/voice_task_draft.dart';
import 'package:momentum/services/voice_task_parser.dart';

void main() {
  for (final command in ['Add', 'Create task', 'Rename', 'Complete']) {
    test('VA_COMMAND_006 rejects incomplete command "$command"', () {
      expect(
        () => VoiceTaskParser().parse(command, now: DateTime(2027, 4, 12)),
        throwsFormatException,
        reason: 'A command missing its task name or target must not produce '
            'a draft that can be saved as a literal task.',
      );
    });
  }

  test('normalized and partial commands fail when a required name is missing',
      () {
    final parser = VoiceTaskParser();
    final now = DateTime(2027, 4, 12);
    for (final command in [
      'Could you please add a task?',
      'Remind me to',
      'Rename grocery list to',
      'Rename to grocery list',
      'Set',
      'बनाओ काम।',
      'बदलो',
    ]) {
      expect(() => parser.parse(command, now: now), throwsFormatException,
          reason: command);
    }
  });

  test('free-text and explicit creation can use command words as task titles',
      () {
    final parser = VoiceTaskParser();
    final now = DateTime(2027, 4, 12);
    final title = parser.parse('Read the report', now: now).single;
    final explicit = parser.parse('Add Complete', now: now).single;
    expect(title.action, VoiceTaskAction.add);
    expect(title.title, 'Read the report');
    expect(explicit.action, VoiceTaskAction.add);
    expect(explicit.title, 'Complete');
  });
}
