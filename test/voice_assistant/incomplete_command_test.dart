import 'package:flutter_test/flutter_test.dart';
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
}
