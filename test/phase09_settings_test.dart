import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/screens/home_views.dart';
import 'package:momentum/services/hive_service.dart';

void main() {
  late HiveService service;
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('momentum_settings_');
    Hive.init(directory.path);
    service = HiveService.forTesting(boxName: 'phase09_settings');
    await service.init();
  });

  tearDown(() async {
    await TestWidgetsFlutterBinding.instance.runAsync(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
  });

  Future<void> show(WidgetTester tester, Widget view, double scale) async {
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: view,
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('More offers a clear path back from an unmatched query',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    try {
      await show(tester, MoreView(service: service), 2);
      await tester.enterText(find.byType(TextField), 'no feature matches this');
      await tester.pumpAndSettle();
      expect(find.text('No matching features'), findsOneWidget);
      expect(
        tester
            .widgetList<Semantics>(find.byType(Semantics))
            .any((widget) => widget.properties.liveRegion == true),
        isTrue,
      );
      await tester.tap(find.text('Show all features'));
      await tester.pumpAndSettle();
      expect(find.text('Quick access'), findsOneWidget);
      expect(find.text('No matching features'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('Settings keeps controls reachable across widths and text scales',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final width in [
      320.0,
      360.0,
      390.0,
      430.0,
      768.0,
      1024.0,
      1280.0,
      1440.0
    ]) {
      for (final scale in [1.0, 1.3, 1.5, 2.0]) {
        tester.view.physicalSize = Size(width, 844);
        await tester.pumpWidget(const SizedBox.shrink());
        await show(tester, SettingsView(service: service), scale);
        expect(find.text('Appearance'), findsOneWidget);
        expect(
            find.text('Use system appearance').hitTestable(), findsOneWidget);
        final reminders = find.text('Motivation and reminders').hitTestable();
        await tester.scrollUntilVisible(reminders, 180);
        await tester.pumpAndSettle();
        expect(reminders, findsOneWidget, reason: '$width px at $scale×');
        expect(tester.takeException(), isNull, reason: '$width px at $scale×');
      }
    }
  });

  testWidgets(
      'More search can be reached and cleared by keyboard at large text',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    try {
      await show(tester, MoreView(service: service), 2);

      final search = tester.widget<EditableText>(find.byType(EditableText));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(search.focusNode.hasPrimaryFocus, isFalse,
          reason: 'The Settings toolbar action precedes the feature search.');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(search.focusNode.hasPrimaryFocus, isTrue);
      tester.testTextInput.enterText('missing feature');
      await tester.pumpAndSettle();
      final empty = find.text('No matching features');
      expect(
        find.ancestor(
            of: empty,
            matching: find.byWidgetPredicate((widget) =>
                widget is Semantics && widget.properties.liveRegion == true)),
        findsOneWidget,
      );
      expect(
          find.byTooltip('Clear feature search').hitTestable(), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(search.focusNode.hasPrimaryFocus, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(search.controller.text, isEmpty);
      expect(empty, findsNothing);
      expect(find.text('Quick access').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
