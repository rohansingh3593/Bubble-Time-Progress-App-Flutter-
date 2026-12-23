import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/screens/home_views.dart';
import 'package:momentum/screens/local_web_view.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/local_web_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('momentum/local_web');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  late HiveService store;
  late LocalWebController controller;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('local_web_view_');
    Hive.init(directory.path);
    store = HiveService.forTesting(
      boxName: 'local_web_view',
      cloudSyncAvailable: false,
      apiBaseUrl: 'https://example.invalid',
      webSocketUrl: 'wss://example.invalid/ws',
    );
    await store.init();
    controller = LocalWebController(store);
  });

  tearDown(() async {
    controller.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets(
      'More opens Local Web without requesting network access until Start',
      (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return false;
    });
    await tester.pumpWidget(
        MaterialApp(home: MoreView(service: store, localWeb: controller)));
    await tester.tap(find.text('Local Web').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('unencrypted HTTP'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.tap(find.text('Start Local Web'));
    await tester.pumpAndSettle();
    expect(calls, ['isEmulator', 'requestAccess']);
    expect(find.textContaining('Allow local network access'), findsOneWidget);
    expect(controller.url, isNull);
  });

  testWidgets('Instructions scroll on a small screen before sharing',
      (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return false;
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      home: LocalWebView(controller: controller),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.5),
        ),
        child: child!,
      ),
    ));
    await tester.tap(find.text('Instructions'));
    await tester.pumpAndSettle();

    expect(find.text('Same Wi-Fi').hitTestable(), findsOneWidget);
    expect(find.text('Phone hotspot').hitTestable(), findsOneWidget);
    final scrollable = find.descendant(
      of: find.byKey(const PageStorageKey('local-web-instructions')),
      matching: find.byType(Scrollable),
    );
    final permissionHelp = find.textContaining('Android Settings');
    await tester.scrollUntilVisible(permissionHelp, 250,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(permissionHelp.hitTestable(), findsOneWidget);

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Start Local Web'), findsOneWidget);
    expect(calls, isEmpty);
    expect(controller.url, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'reject unsupported addresses and ask which private network to share',
      (tester) async {
    final networks = <Map<String, Object>>[
      {'name': 'wlan0', 'address': '192.0.2.1', 'prefix': 24},
    ];
    messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
              'isEmulator' => false,
              'requestAccess' => true,
              _ => networks,
            });
    await tester
        .pumpWidget(MaterialApp(home: LocalWebView(controller: controller)));
    await tester.tap(find.text('Start Local Web'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No supported address'), findsOneWidget);
    networks.addAll([
      {'name': 'ap0', 'address': '192.168.43.1', 'prefix': 24},
      {'name': 'wlan0', 'address': '192.168.1.4', 'prefix': 24},
    ]);
    await tester.tap(find.text('Start Local Web'));
    await tester.pumpAndSettle();
    expect(controller.choices.length, 2);
    expect(controller.url, isNull);
    expect(find.textContaining('192.168.43.1'), findsOneWidget);
    expect(find.textContaining('192.168.1.4'), findsOneWidget);
    networks.clear();
    await tester.ensureVisible(find.textContaining('192.168.1.4'));
    await tester.tap(find.textContaining('192.168.1.4'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No supported address'), findsOneWidget);
    expect(controller.url, isNull);
  });

  test('cancelling during device detection prevents a late start', () async {
    final result = Completer<bool>();
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) {
      calls++;
      return result.future;
    });
    final start = controller.start();
    await controller.start();
    expect(controller.busy, isTrue);
    controller.stop();
    result.complete(true);
    await start;
    expect(calls, 1);
    expect(controller.busy, isFalse);
    expect(controller.url, isNull);
  });

  testWidgets(
      'emulator shows its launcher fallback and keeps the screen on until sharing stops',
      (tester) async {
    final calls = <String>[];
    final keepScreenOn = <bool>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'setKeepScreenOn') {
        keepScreenOn.add(call.arguments as bool);
        return null;
      }
      return call.method == 'isEmulator';
    });
    await tester
        .pumpWidget(MaterialApp(home: LocalWebView(controller: controller)));
    await tester.runAsync(() => controller.start());
    await tester.pumpAndSettle();
    expect(controller.usingAdb, isTrue);
    expect(calls, ['isEmulator', 'setKeepScreenOn']);
    expect(keepScreenOn, [true]);
    expect(controller.url, 'http://127.0.0.1:8765');
    expect(find.textContaining('default browser'), findsOneWidget);
    expect(find.textContaining('Local-Web.cmd'), findsOneWidget);
    expect(find.textContaining('PowerShell'), findsNothing);
    expect(find.textContaining('10.0.2.'), findsNothing);
    final code = controller.code;
    await tester.tap(find.text('Instructions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(controller.url, 'http://127.0.0.1:8765');
    expect(controller.code, code);
    expect(keepScreenOn, [true]);
    await tester.ensureVisible(find.text('Stop sharing'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stop sharing'));
    await tester.pumpAndSettle();
    expect(controller.url, isNull);
    expect(controller.code, isNull);
    expect(keepScreenOn, [true, false]);
  });

  testWidgets('linked storage has no start button', (tester) async {
    await tester.runAsync(() => Hive.box<List>(store.boxName)
        .put('__meta_cloud_account__', ['linked']));
    await tester
        .pumpWidget(MaterialApp(home: LocalWebView(controller: controller)));
    expect(find.text('Start Local Web'), findsNothing);
    expect(find.textContaining('unlinked task database'), findsOneWidget);
  });
}
