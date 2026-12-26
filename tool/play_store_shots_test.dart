// Run this widget test alone with --dart-define=PLAY_SHOTS=build/play-shots.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/main.dart' show MyApp;
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/dashboard_wallpaper_background.dart';

import 'capture_screenshots_test.dart' show seed;

Future<void> _loadFonts() async {
  for (final family in const {
    'Inter': ['assets/fonts/Inter.ttf', 'assets/fonts/Inter-Italic.ttf'],
    'Roboto': ['assets/fonts/Roboto.ttf'],
    'MaterialIcons': ['fonts/MaterialIcons-Regular.otf'],
    'Poppins': [
      'assets/fonts/Poppins-Regular.ttf',
      'assets/fonts/Poppins-Medium.ttf',
      'assets/fonts/Poppins-SemiBold.ttf',
      'assets/fonts/Poppins-Bold.ttf',
    ],
  }.entries) {
    final loader = FontLoader(family.key);
    for (final asset in family.value) {
      loader.addFont(rootBundle.load(asset));
    }
    await loader.load();
  }
}

Future<void> _writeShot(RenderRepaintBoundary boundary, File file) async {
  final image = await boundary.toImage(pixelRatio: 3);
  try {
    if (image.width != 1200 || image.height != 2400) {
      throw StateError('Unexpected phone screenshot dimensions');
    }
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) throw StateError('Could not encode screenshot');
    await file.writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      flush: true,
    );
  } finally {
    image.dispose();
  }
}

void main() {
  const path = String.fromEnvironment('PLAY_SHOTS');
  testWidgets('render three phone previews with sample tasks', (tester) async {
    if (path.isEmpty) fail('Pass --dart-define=PLAY_SHOTS=<output directory>');
    final output = Directory(path)..createSync(recursive: true);
    final temp = Directory.systemTemp.createTempSync('momentum_play_shots_');
    final shadows = debugDisableShadows;
    debugDisableShadows = false;
    tester.view
      ..devicePixelRatio = 3
      ..physicalSize = const Size(1200, 2400);

    try {
      // Resolve the asset in a real async zone before Image.asset can
      // start a competing decode on the widget test's simulated clock.
      const host = SizedBox.expand();
      await tester.pumpWidget(host);
      final hive = await tester.runAsync(() async {
        await _loadFonts();
        Hive.init(temp.path);
        final service = HiveService.instance;
        await service.init(storagePath: temp.path);
        await seed(service);
        final palette = service.getDashboardPalette();
        final wallpaper = dashboardWallpaperAssets[palette]!;
        Object? failure;
        await precacheImage(
          AssetImage(wallpaper),
          tester.element(find.byWidget(host)),
          onError: (error, _) => failure = error,
        );
        if (failure != null) {
          throw StateError('Wallpaper failed to load: $failure');
        }
        return service;
      });
      if (hive == null) fail('Could not prepare preview data and assets');

      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MyApp(hiveService: hive),
      ));
      const screens = ['Today', 'Plan', 'Progress'];
      final navigation = find.byType(NavigationBar);
      for (var index = 0; index < screens.length; index++) {
        final name = screens[index];
        if (index != 0) {
          await tester.tap(find.descendant(
            of: navigation,
            matching: find.text(name),
          ));
        }
        // Advance the app's transitions without waiting for recurring timers.
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.widget<NavigationBar>(navigation).selectedIndex, index);
        expect(find.byType(ErrorWidget), findsNothing);
        final wallpaper = find.byType(DashboardWallpaperBackground).first;
        final image = find.descendant(
          of: wallpaper,
          matching: find.byType(RawImage),
        );
        expect(tester.widget<RawImage>(image.first).image, isNotNull);
        final boundary =
            tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
        final fileName = '0${index + 1}-${name.toLowerCase()}.png';
        final file = File('${output.path}/$fileName');
        await tester.runAsync(() => _writeShot(boundary, file));
        expect(file.lengthSync(), greaterThan(0));
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDisableShadows = shadows;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      await tester.runAsync(() async {
        await Hive.close();
        await temp.delete(recursive: true);
      });
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
