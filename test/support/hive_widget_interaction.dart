import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump();
  await tester.tap(finder.hitTestable());
  await tester.pumpAndSettle();
}

Future<void> tapAndWaitForHive(
  WidgetTester tester,
  Finder finder,
  bool Function() completed, {
  required String expected,
  String Function()? describeFailure,
}) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump();
  await tester.runAsync(() => tester.tap(finder.hitTestable()));
  await waitForHive(tester, completed,
      expected: expected, describeFailure: describeFailure);
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
}

Future<void> waitForHive(
  WidgetTester tester,
  bool Function() completed, {
  required String expected,
  String Function()? describeFailure,
}) async {
  final elapsed = Stopwatch()..start();
  while (!completed() && elapsed.elapsed < const Duration(seconds: 30)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  if (!completed()) {
    fail(
        describeFailure == null ? expected : '$expected. ${describeFailure()}');
  }
}
