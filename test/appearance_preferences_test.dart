import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/constants/dashboard_themes.dart';
import 'package:momentum/main.dart';
import 'package:momentum/screens/home_views.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/dashboard_wallpaper_background.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  test('each stored palette keeps its original wallpaper and crop source', () {
    const wallpaperFile = {
      'forestGlow': '19_Forest_Glow_Version_2.png',
      'emeraldGrey': '02_Emerald_Grey.png',
      'oceanTeal': '23_Ocean_Teal.png',
      'royalFocus': '05_Royal_Focus_Wider_Coastline.png',
      'purpleHaze': '18_Purple_Haze_Version_2.png',
      'roseBlush': '21_Rose_Blush.png',
      'sunsetOrange': '14_Sunset_Orange_Version_2.png',
      'minimalCream': '06_Minimal_Cream.png',
      'arcticBlue': '22_Arctic_Blue.png',
      'oliveLuxe': '25_Olive_Luxe.png',
      'mochaEarth': '26_Mocha_Earth.png',
      'midnightNavy': '13_Midnight_Navy_Version_2.png',
    };
    expect(
      {
        for (final key in wallpaperFile.keys)
          key: dashboardWallpaperAssets[dashboardPaletteTypeFromStorage(key)],
      },
      {
        for (final entry in wallpaperFile.entries)
          entry.key: 'assets/wallpapers/${entry.value}',
      },
    );
    expect(dashboardWallpaperAssets.values.toSet(),
        hasLength(wallpaperFile.length));
  });

  test('palette text and surfaces retain contrast through all theme modes', () {
    for (final palette in DashboardPaletteType.values) {
      for (final type in DashboardThemeType.values) {
        final style = DashboardThemeStyle.of(type, palette: palette);
        final colors = AppThemeColors.fromDashboardStyle(style);
        final darkMode = palette == DashboardPaletteType.midnightNavy ||
            type == DashboardThemeType.dark ||
            type == DashboardThemeType.gamified;
        final combination = '${palette.label} / ${type.label}';
        expect(style.dark, darkMode, reason: combination);
        expect(_contrast(colors.textPrimary, colors.surface),
            greaterThanOrEqualTo(4.5),
            reason: combination);
        expect(_contrast(colors.textPrimary, colors.background),
            greaterThanOrEqualTo(4.5),
            reason: combination);
        expect(
          colors.chartColors.toSet().length,
          greaterThanOrEqualTo(5),
          reason: combination,
        );
        if (!darkMode) {
          expect(style.primary, palette.primary, reason: combination);
          expect(style.heroGradient, palette.heroGradient, reason: combination);
          expect(
            style.animated,
            type == DashboardThemeType.light,
            reason: combination,
          );
        }
      }
    }
  });

  test('default modes have readable surfaces and opaque button foregrounds',
      () {
    for (final type in DashboardThemeType.values) {
      final style = DashboardThemeStyle.of(type);
      final colors = AppThemeColors.fromDashboardStyle(style);
      expect(style.type, type);
      expect(
          style.dark,
          [DashboardThemeType.dark, DashboardThemeType.gamified]
              .contains(type));
      expect(_contrast(colors.textPrimary, colors.surface),
          greaterThanOrEqualTo(4.5));
      expect(_contrast(colors.textMuted, colors.surface),
          greaterThanOrEqualTo(4.5));
      expect(colors.buttonText.a, 1);
      expect(colors.danger, isNot(colors.success));
    }
    expect(dashboardThemeTypeFromStorage('obsolete-theme'),
        DashboardThemeType.dark);
  });

  test('saved font families still resolve to the intended actual typefaces',
      () {
    const typefaces = {
      'modern': 'Inter',
      'elegant': 'Poppins',
      'minimal': 'Manrope',
      'friendly': 'Nunito',
      'professional': 'Roboto',
      'premium': 'Outfit',
      'classic': 'Lato',
      'reading': 'Merriweather',
      'rounded': 'Quicksand',
      'tech': 'Space Grotesk',
      'luxury': 'Plus Jakarta Sans',
      'futuristic': 'Sora',
    };
    expect(AppFontFamily.values.map((family) => family.storageKey),
        typefaces.keys);
    for (final typeface in typefaces.entries) {
      final font = appFontFamilyFromStorage(typeface.key);
      expect(font.familyName, typeface.value);
      expect(font.label, isNotEmpty);
      expect(font.description, isNotEmpty);
    }
    expect(appFontFamilyFromStorage('removed-font').familyName, 'Inter');
    expect(appFontWeightFromStorage('removed-weight').weight, FontWeight.w400);
  });

  testWidgets(
      'appearance settings keep palette and text size across OS and app restarts',
      (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('momentum-appearance-'),
    ))!;
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    tester.view.physicalSize = const Size(430, 860);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final store = (await tester.runAsync(() async {
      Hive.init(directory.path);
      final store = HiveService.forTesting(
        boxName: 'appearance_preferences',
        apiBaseUrl: '',
        webSocketUrl: '',
      );
      await store.init();
      await Hive.box<List>(store.boxName)
          .put('__meta_dashboard_palette__', ['seaCalm']);
      return store;
    }))!;

    Future<void> launch() async {
      await tester
          .pumpWidget(MyApp(hiveService: store, fontFamilyOverride: 'Roboto'));
      await tester.pumpAndSettle();
    }

    Future<void> openSettings() async {
      final moreDestination = find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('More'),
      );
      await tapVisible(tester, moreDestination);
      await tapVisible(tester, find.byTooltip('Open Settings'));
    }

    final screen = find.byType(SettingsView);
    final themePicker =
        find.byType(DropdownButtonFormField<DashboardThemeType>);
    final systemSwitch =
        find.widgetWithText(SwitchListTile, 'Use system appearance');

    Future<void> choose<T>(String choice, bool Function() persisted) async {
      final picker = find.byType(DropdownButtonFormField<T>);
      await Scrollable.ensureVisible(tester.element(picker), alignment: 0.5);
      await tester.pump();
      // The dropdown handles the selection in the zone that opened the menu.
      await tester.runAsync(() => tester.tap(picker.hitTestable()));
      await tester.pumpAndSettle();
      await tapAndWaitForHive(
        tester,
        find.text(choice).hitTestable().last,
        persisted,
        expected: '$choice is saved to Hive',
      );
    }

    await launch();
    expect(store.getDashboardPalette(), DashboardPaletteType.oceanTeal);
    await openSettings();
    await choose<DashboardThemeType>(
      'Calm',
      () => store.getDashboardTheme() == DashboardThemeType.calm,
    );
    await choose<DashboardPaletteType>(
      'Royal Focus',
      () => store.getDashboardPalette() == DashboardPaletteType.royalFocus,
    );
    await choose<AppFontScale>(
      'Extra Large',
      () => store.getAppFontScale() == AppFontScale.extraLarge,
    );
    await tapAndWaitForHive(
      tester,
      systemSwitch,
      store.getFollowSystemTheme,
      expected: 'System appearance is enabled',
    );
    expect(themePicker, findsNothing);
    expect(Theme.of(tester.element(screen)).brightness, Brightness.light);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(store.getDashboardTheme(), DashboardThemeType.dark);
    expect(Theme.of(tester.element(screen)).brightness, Brightness.dark);
    expect(
      MediaQuery.textScalerOf(tester.element(screen)).scale(20),
      closeTo(23, 0.001),
    );
    final selectedWallpaper =
        dashboardWallpaperAssets[DashboardPaletteType.royalFocus]!;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final box = Hive.box<List>(store.boxName);
      // Hive updates its in-memory values before the disk write completes.
      await box.flush();
      await box.close();
      await store.init();
    });
    await launch();
    final wallpaper = find.byKey(ValueKey<String>(selectedWallpaper));
    expect(wallpaper, findsOneWidget);
    expect(tester.widget<Image>(wallpaper).fit, BoxFit.cover);
    expect(Theme.of(tester.element(wallpaper)).brightness, Brightness.dark);

    await openSettings();
    await tapAndWaitForHive(
      tester,
      systemSwitch,
      () => !store.getFollowSystemTheme(),
      expected: 'System appearance is disabled',
    );
    expect(themePicker, findsOneWidget);
    expect(store.getDashboardTheme(), DashboardThemeType.calm);
    expect(store.getAppFontScale(), AppFontScale.extraLarge);
    expect(Theme.of(tester.element(screen)).brightness, Brightness.light);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.runAsync(() => Hive.box<List>(store.boxName).flush());
  }, timeout: const Timeout(Duration(minutes: 2)));
}

double _contrast(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  return (math.max(foregroundLuminance, backgroundLuminance) + 0.05) /
      (math.min(foregroundLuminance, backgroundLuminance) + 0.05);
}
