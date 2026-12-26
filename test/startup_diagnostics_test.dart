import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/main.dart';
import 'package:momentum/services/recovery_diagnostics.dart';

void main() {
  test('diagnostics retain package frames and omit private exception context',
      () {
    final original = debugPrint;
    final messages = <String>[];
    debugPrint = (message, {wrapWidth}) => messages.add(message!);
    addTearDown(() => debugPrint = original);

    recordRecoveryFailure(
      'startup.storage',
      StateError('synthetic-private-journal'),
      StackTrace.fromString('''
#0      storage (package:momentum/services/hive_service.dart:25:4)
#1      syntheticPrivate (file:///C:/synthetic-private/path.dart:15:2)
'''),
    );

    final line = messages.single;
    expect(line, startsWith('momentum.recovery '));
    final event =
        jsonDecode(line.substring('momentum.recovery '.length)) as Map;
    expect(event['exception'], 'StateError');
    expect(event['severity'], 'recoverable');
    expect(
        event['frames'], ['package:momentum/services/hive_service.dart:25:4']);
    expect(line, isNot(contains('synthetic-private')));
  });

  test('memory pressure emits only runtime warning metadata', () {
    final original = debugPrint;
    final messages = <String>[];
    debugPrint = (message, {wrapWidth}) => messages.add(message!);
    addTearDown(() => debugPrint = original);

    recordMemoryPressure();

    final event =
        jsonDecode(messages.single.substring('momentum.recovery '.length))
            as Map<String, dynamic>;
    expect(DateTime.parse(event.remove('timestamp') as String).isUtc, isTrue);
    expect(event, {
      'operation': 'runtime.memory_pressure',
      'severity': 'recoverable',
      'status': 'warning',
    });
  });

  testWidgets('failed app setup presents recovery without reopening storage',
      (tester) async {
    var opens = 0;
    await tester.pumpWidget(MomentumStartup(
      initialize: () async => opens++,
      buildApp: () => throw StateError('synthetic-private-startup'),
    ));
    await tester.pumpAndSettle();
    expect(opens, 1);
    expect(find.textContaining('could not load the app'), findsOneWidget);
    expect(find.textContaining('synthetic-private-startup'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
}
