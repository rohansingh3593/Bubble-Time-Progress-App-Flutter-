import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'models/motivation_motto.dart';
import 'services/hive_service.dart';
import 'services/local_web_controller.dart';
import 'screens/local_web_view.dart';
import 'services/hive_migration_backup.dart';
import 'services/local_recovery.dart';
import 'services/recovery_diagnostics.dart';
import 'screens/productivity_timeline_view.dart';
import 'constants/dashboard_themes.dart';
import 'utils/text_formatters.dart';
import 'widgets/app_text.dart';
import 'widgets/dashboard_wallpaper_background.dart';
import 'screens/home_views.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) => recordRecoveryFailure(
        'flutter.framework',
        details.exception,
        details.stack,
        severity: RecoverySeverity.unexpected,
      );
  PlatformDispatcher.instance.onError = (error, stackTrace) {
    recordRecoveryFailure('flutter.async', error, stackTrace,
        severity: RecoverySeverity.unexpected);
    return true;
  };
  ErrorWidget.builder = (_) => const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: Text('This view could not open. Go back or restart Momentum.'),
        ),
      );
  await runWithMomentumStorage(() {
    // Read the initial preferences inside the guarded startup boundary.
    final storage = HiveService.instance;
    storage.getDashboardPalette();
    storage.getAppFontFamily();
    storage.getAppFontScale();
    storage.getAppFontWeight();
    storage.getStartScreen();
    return MyApp(hiveService: storage);
  });
}

Future<void> _initializeStorage() async {
  final path = kIsWeb ? null : (await getApplicationDocumentsDirectory()).path;
  if (path != null) Hive.init(path);
  await HiveService.instance.init(storagePath: path);
}

Future<void> runWithMomentumStorage(Widget Function() buildApp) async {
  runApp(MomentumStartup(initialize: _initializeStorage, buildApp: buildApp));
}

class MomentumStartup extends StatefulWidget {
  const MomentumStartup({
    super.key,
    required this.initialize,
    required this.buildApp,
    this.waitLimit = const Duration(seconds: 20),
  });

  final Future<void> Function() initialize;
  final Widget Function() buildApp;
  final Duration waitLimit;

  @override
  State<MomentumStartup> createState() => _MomentumStartupState();
}

class _MomentumStartupState extends State<MomentumStartup> {
  Timer? _deadline;
  Widget? _app;
  String? _message;
  bool _pending = false;
  bool _retry = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    if (_pending) return;
    setState(() {
      _pending = true;
      _message = null;
      _retry = false;
    });
    _deadline = Timer(widget.waitLimit, () {
      if (!mounted) return;
      setState(() => _message =
          'Opening local data is taking longer than expected. Wait for it to finish, or close and reopen Momentum.');
    });
    var storageOpened = false;
    try {
      await widget.initialize();
      storageOpened = true;
      if (!mounted) return;
      final app = widget.buildApp();
      setState(() => _app = app);
    } catch (error, stackTrace) {
      recordRecoveryFailure(
        storageOpened ? 'startup.preferences' : 'startup.storage',
        error,
        stackTrace,
        severity: storageOpened || error is HiveSchemaVersionException
            ? RecoverySeverity.fatal
            : RecoverySeverity.recoverable,
        category: switch (error) {
          HiveSchemaVersionException() => 'unsupported_schema',
          _ when isStorageFull(error) => 'storage_full',
          HiveMigrationException() => 'migration_or_recovery_required',
          _ => storageOpened ? 'preferences_failed' : 'open_failed',
        },
      );
      if (!mounted) return;
      setState(() {
        _retry = !storageOpened && error is! HiveSchemaVersionException;
        _message = switch (error) {
          HiveSchemaVersionException() => error.message,
          _ when isStorageFull(error) => storageFullMessage,
          HiveMigrationException() => error.message,
          _ when storageOpened =>
            'Momentum opened your local data but could not load the app. Close and reopen Momentum. If this repeats, keep your data and consult the storage recovery guide.',
          _ =>
            'Momentum could not open your local data. Close other Momentum windows, check available storage, then try again.',
        };
      });
    } finally {
      _deadline?.cancel();
      if (mounted) setState(() => _pending = false);
    }
  }

  @override
  void dispose() {
    _deadline?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _app ??
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('Momentum storage')),
          body: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              if (_message case final message?)
                Semantics(liveRegion: true, child: Text(message))
              else
                const LinearProgressIndicator(
                    semanticsLabel: 'Opening local data'),
              if (_retry && !_pending) ...[
                const SizedBox(height: 12),
                FilledButton(onPressed: _start, child: const Text('Try again')),
              ],
            ],
          ),
        ),
      );
}

class MyApp extends StatelessWidget {
  final HiveService hiveService;
  final String? fontFamilyOverride;

  const MyApp({super.key, required this.hiveService, this.fontFamilyOverride});

  TextTheme _googleFontTextTheme(AppFontFamily fontFamily, TextTheme base) {
    TextStyle font(TextStyle? style) =>
        GoogleFonts.getFont(fontFamily.familyName, textStyle: style);

    return TextTheme(
      displayLarge: font(base.displayLarge),
      displayMedium: font(base.displayMedium),
      displaySmall: font(base.displaySmall),
      headlineLarge: font(base.headlineLarge),
      headlineMedium: font(base.headlineMedium),
      headlineSmall: font(base.headlineSmall),
      titleLarge: font(base.titleLarge),
      titleMedium: font(base.titleMedium),
      titleSmall: font(base.titleSmall),
      bodyLarge: font(base.bodyLarge),
      bodyMedium: font(base.bodyMedium),
      bodySmall: font(base.bodySmall),
      labelLarge: font(base.labelLarge),
      labelMedium: font(base.labelMedium),
      labelSmall: font(base.labelSmall),
    );
  }

  TextTheme _textThemeFor(
    DashboardThemeStyle style, {
    required AppFontFamily fontFamily,
    required AppFontWeightChoice fontWeight,
  }) {
    final baseMaterial =
        ThemeData(brightness: style.dark ? Brightness.dark : Brightness.light)
            .textTheme;
    final base = fontFamilyOverride == null
        ? _googleFontTextTheme(fontFamily, baseMaterial)
        : baseMaterial.apply(fontFamily: fontFamilyOverride);
    final initial = base.apply(
      bodyColor: style.textPrimary,
      displayColor: style.textPrimary,
    );
    final regular = fontWeight.weight;
    final emphasis =
        regular.value < FontWeight.w500.value ? FontWeight.w500 : regular;

    TextStyle? role(TextStyle? source, FontWeight weight, {Color? color}) =>
        source?.copyWith(
          color: color,
          fontWeight: weight,
          letterSpacing: 0,
          fontFeatures: const [FontFeature.tabularFigures()],
        );

    return initial.copyWith(
      displayLarge: role(initial.displayLarge, emphasis),
      displayMedium: role(initial.displayMedium, emphasis),
      displaySmall: role(initial.displaySmall, emphasis),
      headlineLarge: role(initial.headlineLarge, emphasis),
      headlineMedium: role(initial.headlineMedium, emphasis),
      headlineSmall: role(initial.headlineSmall, emphasis),
      titleLarge: role(initial.titleLarge, emphasis),
      titleMedium: role(initial.titleMedium, emphasis),
      titleSmall: role(initial.titleSmall, emphasis),
      bodyLarge: role(initial.bodyLarge, regular),
      bodyMedium: role(initial.bodyMedium, regular),
      bodySmall: role(initial.bodySmall, regular, color: style.textMuted),
      labelLarge: role(initial.labelLarge, emphasis),
      labelMedium: role(initial.labelMedium, regular),
      labelSmall: role(initial.labelSmall, regular, color: style.textMuted),
    );
  }

  @override
  Widget build(BuildContext context) {
    MediaQuery.platformBrightnessOf(context);
    return ValueListenableBuilder(
      valueListenable: hiveService.getBoxListenable(),
      builder: (context, box, _) {
        final dashboardStyle = DashboardThemeStyle.of(
            hiveService.getDashboardTheme(),
            palette: hiveService.getDashboardPalette());
        final appTextTheme = _textThemeFor(
          dashboardStyle,
          fontFamily: hiveService.getAppFontFamily(),
          fontWeight: hiveService.getAppFontWeight(),
        );
        final dashboardTheme =
            AppThemeColors.fromDashboardStyle(dashboardStyle);
        final border = dashboardStyle.textPrimary.withValues(alpha: 0.12);
        final primary = dashboardStyle.primary;
        final onPrimary =
            primary.computeLuminance() >= 0.179 ? Colors.black : Colors.white;
        final controlShape = RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        );
        const controlSize = Size(48, 48);
        return MaterialApp(
          title: 'Momentum',
          debugShowCheckedModeBanner: false,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  textScaler: _AppTextScaler(MediaQuery.textScalerOf(context),
                      hiveService.getAppFontScale().scale)),
              child: child!),
          theme: ThemeData(
            useMaterial3: true,
            visualDensity: VisualDensity.standard,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            inputDecorationTheme: InputDecorationTheme(
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              contentPadding: const EdgeInsets.all(16),
            ),
            filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: onPrimary,
                minimumSize: controlSize,
                shape: controlShape,
              ),
            ),
            outlinedButtonTheme: OutlinedButtonThemeData(
              style: OutlinedButton.styleFrom(
                foregroundColor: dashboardStyle.textPrimary,
                minimumSize: controlSize,
                shape: controlShape,
              ),
            ),
            textButtonTheme: TextButtonThemeData(
              style: TextButton.styleFrom(shape: controlShape),
            ),
            brightness:
                dashboardStyle.dark ? Brightness.dark : Brightness.light,
            colorScheme: ColorScheme.fromSeed(
              seedColor: dashboardStyle.primary,
              primary: primary,
              secondary: dashboardStyle.secondary,
              surface: dashboardStyle.surface,
              onPrimary: onPrimary,
              onSecondary: AppThemeColors.readableTextOn(
                  dashboardStyle.secondary, dashboardStyle),
              onSurface: dashboardStyle.textPrimary,
              onSurfaceVariant: dashboardStyle.textMuted,
              outlineVariant: border,
              brightness:
                  dashboardStyle.dark ? Brightness.dark : Brightness.light,
            ),
            scaffoldBackgroundColor: dashboardStyle.background,
            textTheme: appTextTheme,
            primaryTextTheme: appTextTheme.apply(
                bodyColor: dashboardTheme.inverseText,
                displayColor: dashboardTheme.inverseText),
            extensions: [dashboardTheme],
            appBarTheme: AppBarTheme(
              backgroundColor: dashboardStyle.background,
              foregroundColor: dashboardStyle.textPrimary,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
              titleTextStyle: appTextTheme.titleLarge,
              iconTheme: IconThemeData(
                color: dashboardStyle.textMuted,
                size: 20,
              ),
            ),
            navigationBarTheme: NavigationBarThemeData(
              indicatorShape: controlShape,
            ),
            navigationRailTheme: NavigationRailThemeData(
              indicatorShape: controlShape,
            ),
            dividerTheme: DividerThemeData(
              color: border,
              space: 1,
              thickness: 1,
            ),
            bottomNavigationBarTheme: BottomNavigationBarThemeData(
              backgroundColor: dashboardStyle.surface,
              selectedItemColor: dashboardStyle.primary,
              unselectedItemColor: dashboardStyle.textMuted,
            ),
            cardTheme: CardThemeData(
              color: dashboardStyle.surface,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              shape: RoundedRectangleBorder(
                side: BorderSide(color: border),
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            dialogTheme: DialogThemeData(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            progressIndicatorTheme: ProgressIndicatorThemeData(
              color: dashboardStyle.primary,
              linearTrackColor: dashboardStyle.elevatedSurface,
              circularTrackColor: dashboardStyle.elevatedSurface,
            ),
            floatingActionButtonTheme: FloatingActionButtonThemeData(
              backgroundColor: primary,
              foregroundColor: onPrimary,
              elevation: 0,
              focusElevation: 0,
              hoverElevation: 0,
              shape: controlShape,
            ),
            chipTheme: ChipThemeData(
              selectedColor: dashboardStyle.primary.withAlpha(46),
              backgroundColor: dashboardStyle.elevatedSurface,
              labelStyle: appTextTheme.labelLarge
                  ?.copyWith(color: dashboardStyle.textPrimary),
              secondaryLabelStyle: appTextTheme.labelLarge
                  ?.copyWith(color: dashboardStyle.textPrimary),
              side: BorderSide(color: border),
              shape: controlShape,
            ),
            elevatedButtonTheme: ElevatedButtonThemeData(
              style: ElevatedButton.styleFrom(
                backgroundColor: dashboardTheme.filledButton,
                foregroundColor: onPrimary,
                elevation: 0,
                shape: controlShape,
              ),
            ),
          ),
          home: MainScreen(hiveService: hiveService),
        );
      },
    );
  }
}

class MainScreen extends StatefulWidget {
  final HiveService hiveService;

  const MainScreen({super.key, required this.hiveService});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  late final LocalWebController? _localWeb = !kIsWeb && Platform.isAndroid
      ? LocalWebController(widget.hiveService)
      : null;
  int _selectedIndex = 0;
  final _navigators = List.generate(4, (_) => GlobalKey<NavigatorState>());
  final _visited = <int>{};
  final _canGoBack = List.filled(4, false);
  Timer? _mottoTimer;
  bool _mottoDialogOpen = false;
  Listenable? _mottoStorageListenable;
  String? _mottoReminderSignature;

  bool get _appIsActive =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _mottoStorageListenable = widget.hiveService.getBoxListenable()
      ..addListener(_handleMottoStorageChanged);
    _selectedIndex = widget.hiveService.getStartScreen();
    _visited.add(_selectedIndex);
    _scheduleMottoReminder();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _localWeb?.dispose();
    _mottoStorageListenable?.removeListener(_handleMottoStorageChanged);
    _mottoTimer?.cancel();
    super.dispose();
  }

  @override
  void didHaveMemoryPressure() => recordMemoryPressure();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _localWeb?.stop(
          'Sharing stopped because Momentum was hidden or the phone was locked.');
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_flushLocalStorage());
    }
    _scheduleMottoReminder();
  }

  Future<void> _flushLocalStorage() async {
    try {
      await widget.hiveService.flush();
    } catch (error, stackTrace) {
      recordRecoveryFailure('storage.flush', error, stackTrace);
    }
  }

  void _handleMottoStorageChanged() {
    final signature = _currentMottoReminderSignature();
    if (signature == _mottoReminderSignature) return;
    _scheduleMottoReminder();
  }

  String _currentMottoReminderSignature() {
    final settings = widget.hiveService.getMottoReminderSettings();
    final activeMottoIds = widget.hiveService
        .getMotivationMottos()
        .where((motto) => motto.enabled)
        .map((motto) => motto.id)
        .join(',');
    return '${settings.popupEnabled}|${settings.effectiveFrequencyMinutes}|$activeMottoIds';
  }

  void _scheduleMottoReminder() {
    _mottoTimer?.cancel();
    if (!mounted || !_appIsActive || _mottoDialogOpen) return;
    _mottoReminderSignature = _currentMottoReminderSignature();
    final settings = widget.hiveService.getMottoReminderSettings();
    if (!settings.popupEnabled ||
        widget.hiveService.getNextMotivationMotto() == null) {
      return;
    }
    final interval = Duration(minutes: settings.effectiveFrequencyMinutes);
    _mottoTimer = Timer(interval, () => unawaited(_showMottoReminderIfReady()));
  }

  Future<void> _showMottoReminderIfReady() async {
    if (!mounted || !_appIsActive || _mottoDialogOpen) return;
    final settings = widget.hiveService.getMottoReminderSettings();
    if (!settings.popupEnabled) return;
    if (_canGoBack[_selectedIndex] ||
        ModalRoute.of(context)?.isCurrent != true ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null) {
      _scheduleMottoReminder();
      return;
    }
    final motto = widget.hiveService.getNextMotivationMotto();
    if (motto == null) {
      _scheduleMottoReminder();
      return;
    }
    _mottoDialogOpen = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => _MottoReminderDialog(
            hiveService: widget.hiveService, initialMotto: motto),
      );
    } finally {
      _mottoDialogOpen = false;
      if (mounted) _scheduleMottoReminder();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isTodayHome = _selectedIndex == 0 && !_canGoBack[0];
    final content = IndexedStack(
      index: _selectedIndex,
      children: List.generate(
          4,
          (index) => !_visited.contains(index)
              ? const SizedBox.shrink()
              : TickerMode(
                  enabled: index == _selectedIndex,
                  child: NotificationListener<NavigationNotification>(
                    onNotification: (notification) {
                      if (mounted &&
                          _canGoBack[index] != notification.canHandlePop) {
                        setState(() =>
                            _canGoBack[index] = notification.canHandlePop);
                      }
                      return true;
                    },
                    child: Navigator(
                      key: _navigators[index],
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                        builder: (_) => switch (index) {
                          0 => TodayView(service: widget.hiveService),
                          1 => PlanView(service: widget.hiveService),
                          2 => ProductivityTimelineView(
                              hiveService: widget.hiveService),
                          _ => MoreView(
                              service: widget.hiveService, localWeb: _localWeb),
                        },
                      ),
                    ),
                  ),
                )),
    );
    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 840;
      return PopScope(
          canPop: _selectedIndex == 0 && !_canGoBack[0],
          onPopInvokedWithResult: (didPop, result) async {
            if (didPop) return;
            final navigator = _navigators[_selectedIndex].currentState;
            if (_canGoBack[_selectedIndex]) {
              // maybePop respects an editor's own draft/save guard.
              await navigator?.maybePop();
            } else {
              _selectDestination(0);
            }
          },
          child: Scaffold(
            body: Row(children: [
              wide
                  ? NavigationRail(
                      selectedIndex: _selectedIndex,
                      labelType: NavigationRailLabelType.all,
                      onDestinationSelected: _selectDestination,
                      destinations: const [
                          NavigationRailDestination(
                              icon: Icon(Icons.today_outlined),
                              label: Text('Today')),
                          NavigationRailDestination(
                              icon: Icon(Icons.calendar_month_outlined),
                              label: Text('Plan')),
                          NavigationRailDestination(
                              icon: Icon(Icons.insights_outlined),
                              label: Text('Progress')),
                          NavigationRailDestination(
                              icon: Icon(Icons.grid_view), label: Text('More')),
                        ])
                  : const SizedBox.shrink(),
              Expanded(
                child: ValueListenableBuilder(
                  valueListenable: widget.hiveService.getBoxListenable(),
                  child: Theme(
                    data: theme.copyWith(
                      scaffoldBackgroundColor: Colors.transparent,
                      appBarTheme: theme.appBarTheme.copyWith(
                        backgroundColor: Colors.transparent,
                        surfaceTintColor: Colors.transparent,
                        scrolledUnderElevation: 0,
                      ),
                    ),
                    child: content,
                  ),
                  builder: (context, _, child) {
                    final palette = widget.hiveService.getDashboardPalette();
                    final style = DashboardThemeStyle.of(
                      widget.hiveService.getDashboardTheme(),
                      palette: palette,
                    );
                    return DashboardWallpaperBackground(
                      palette: palette,
                      style: style,
                      overlayOpacity:
                          isTodayHome ? null : (style.dark ? 0.64 : 0.56),
                      child: child!,
                    );
                  },
                ),
              ),
            ]),
            bottomNavigationBar: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_localWeb case final controller?)
                  LocalWebBar(controller: controller),
                if (!wide)
                  NavigationBar(
                      selectedIndex: _selectedIndex,
                      onDestinationSelected: _selectDestination,
                      destinations: const [
                        NavigationDestination(
                            icon: Icon(Icons.today_outlined), label: 'Today'),
                        NavigationDestination(
                            icon: Icon(Icons.calendar_month_outlined),
                            label: 'Plan'),
                        NavigationDestination(
                            icon: Icon(Icons.insights_outlined),
                            label: 'Progress'),
                        NavigationDestination(
                            icon: Icon(Icons.grid_view), label: 'More'),
                      ]),
              ],
            ),
          ));
    });
  }

  void _selectDestination(int index) {
    if (index == _selectedIndex) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedIndex = index;
      _visited.add(index);
    });
  }
}

class _MottoReminderDialog extends StatefulWidget {
  const _MottoReminderDialog(
      {required this.hiveService, required this.initialMotto});

  final HiveService hiveService;
  final MotivationMotto initialMotto;

  @override
  State<_MottoReminderDialog> createState() => _MottoReminderDialogState();
}

class _MottoReminderDialogState extends State<_MottoReminderDialog> {
  late MotivationMotto _current;
  MotivationMotto? _retryMotto;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _current = widget.initialMotto;
    unawaited(_recordShown(_current));
  }

  Future<void> _recordShown(MotivationMotto motto) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _retryMotto = null;
    });
    try {
      await widget.hiveService.markMotivationMottoShown(motto.id);
      if (mounted) _current = motto;
    } catch (error, stackTrace) {
      recordRecoveryFailure('reminder.record_shown', error, stackTrace);
      if (mounted) _retryMotto = motto;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _showNext() async {
    if (_saving || _retryMotto != null) return;
    final next =
        widget.hiveService.getNextMotivationMotto(excludeId: _current.id);
    if (next != null) await _recordShown(next);
  }

  @override
  Widget build(BuildContext context) {
    final style = DashboardThemeStyle.of(widget.hiveService.getDashboardTheme(),
        palette: widget.hiveService.getDashboardPalette());
    final retry = _retryMotto;
    return AlertDialog(
      title: const Text('💡 Daily Motivation'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_current.quote,
                style: TextStyle(
                    color: style.textPrimary,
                    fontSize: responsiveFont(context, 18),
                    fontWeight: FontWeight.w700,
                    height: 1.2)),
            if (_current.author.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('— ${toTitleCase(_current.author.trim())}',
                  style: TextStyle(
                      color: style.textMuted,
                      fontStyle: FontStyle.italic,
                      fontWeight: FontWeight.w700)),
            ],
            const SizedBox(height: 12),
            Text(
                toTitleCaseMetadata([
                  _current.category,
                  _current.enabled ? 'Active' : 'Disabled',
                ]),
                style: TextStyle(
                    color: style.textMuted,
                    fontSize: responsiveFont(context, 12),
                    fontWeight: FontWeight.w500)),
            if (retry != null)
              const Text('Could not save reminder history. Please retry.'),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close')),
        if (retry != null)
          TextButton(
              onPressed: () => _recordShown(retry), child: const Text('Retry'))
        else
          TextButton(
              onPressed: _saving ? null : _showNext,
              child: const Text('Next Quote')),
        ElevatedButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Got It')),
      ],
    );
  }
}

class _AppTextScaler extends TextScaler {
  const _AppTextScaler(this.platform, this.factor);
  final TextScaler platform;
  final double factor;
  @override
  double scale(double fontSize) => platform.scale(fontSize) * factor;
  @override
  double get textScaleFactor {
    const referenceSize = 14.0;
    return scale(referenceSize) / referenceSize;
  }
}
