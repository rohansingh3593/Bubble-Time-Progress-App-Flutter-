import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/screens/play_privacy_view.dart';

void main() {
  const channel = MethodChannel('momentum/policy');
  const url = 'https://example.org/privacy';
  const button = 'Open policy in browser';

  testWidgets('offline policy is readable on narrow screens with large type',
      (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.binding.setSurfaceSize(const Size(320, 480));
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 480),
            textScaler: TextScaler.linear(2),
          ),
          child: const PlayPrivacyView(
            publisher: '',
            supportEmail: '',
            policyUrl: '',
          ),
        ),
      ),
    );
    expect(find.textContaining('offline without an account'), findsOneWidget);
    expect(find.text('Voice and photos'), findsOneWidget);
    expect(find.text('Backups and sharing'), findsOneWidget);
    expect(find.text(button), findsNothing);
    expect(find.textContaining('Published by'), findsNothing);
    expect(find.text('Privacy questions'), findsNothing);
    final last = find.text('Retention and control');
    await t.ensureVisible(last);
    await t.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('missing, invalid and credential-bearing URLs stay offline',
      (t) async {
    for (final value in [
      'http://example.org',
      'https:///privacy',
      'https://user@example.org',
      'https://[invalid',
    ]) {
      await t.pumpWidget(MaterialApp(home: PlayPrivacyView(policyUrl: value)));
      expect(find.text(button), findsNothing);
      expect(find.text('Voice and photos'), findsOneWidget);
    }
  });

  testWidgets('only explicit browser actions use the configured HTTPS link',
      (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (calls.length == 2) throw PlatformException(code: 'unavailable');
      return calls.length == 1;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await t.pumpWidget(
      const MaterialApp(
        home: PlayPrivacyView(
          publisher: 'Test Publisher',
          supportEmail: 'test@example.org',
          policyUrl: url,
        ),
      ),
    );
    expect(find.text('Published by Test Publisher'), findsOneWidget);
    expect(find.text('test@example.org'), findsOneWidget);
    expect(calls, isEmpty);
    final link = find.text(button);
    await t.ensureVisible(link);
    await t.pumpAndSettle();
    await t.tap(link);
    await t.pumpAndSettle();
    expect(calls.single.method, 'open');
    expect(calls.single.arguments, url);
    expect(find.byType(SnackBar), findsNothing);
    await t.tap(link);
    await t.pumpAndSettle();
    expect(find.text('Could not open the browser.'), findsOneWidget);
    expect(find.text('Retention and control'), findsOneWidget);
  });
}
