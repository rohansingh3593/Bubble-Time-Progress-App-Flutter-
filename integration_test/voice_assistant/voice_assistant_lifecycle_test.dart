import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'voice_device_harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final app = VoiceDeviceHarness()..register();

  testWidgets(
      'VA_LIFECYCLE_001 microphone can be reopened after cancel and navigation',
      (tester) async {
    await app.mount(tester);
    await app.openVoice(tester);
    final coldStart = await startRealMic(tester, 'VA_LIFECYCLE_001 cold');
    await tapVisible(tester, find.text('Cancel recording'));
    await waitFor(tester, () => recordButton.evaluate().isNotEmpty,
        'Cancel did not return the assistant to idle.');
    expect(readTranscript(tester), isEmpty);
    final warmStart = await startRealMic(tester, 'VA_LIFECYCLE_001 warm');
    await tapVisible(tester, find.text('Cancel voice input'));
    await tester.pumpAndSettle();
    expect(transcriptField, findsNothing);

    await tapVisible(tester, find.text('Add by voice'));
    await tester.pumpAndSettle();
    final reopened = await startRealMic(tester, 'VA_LIFECYCLE_001 reopened');
    await tapVisible(tester, find.text('Cancel recording'));
    await waitFor(tester, () => recordButton.evaluate().isNotEmpty,
        'Reopened recorder did not return to idle.');
    expect(readTranscript(tester), isEmpty);
    expect(app.tasks, isEmpty);
    expect(tester.takeException(), isNull);
    debugPrint('VA_METRIC VA_LIFECYCLE_001 cold_ms=$coldStart '
        'warm_ms=$warmStart reopened_ms=$reopened');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
