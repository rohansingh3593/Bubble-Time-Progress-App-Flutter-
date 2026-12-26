import 'package:material_ui/material_ui.dart';

import '../../constants/dashboard_themes.dart';
import '../../services/hive_service.dart';
import '../../widgets/dashboard_wallpaper_background.dart';

class MagicTodoScaffold extends StatefulWidget {
  const MagicTodoScaffold({
    super.key,
    required this.title,
    required this.onBack,
    required this.body,
    this.footer,
  });

  final String title;
  final VoidCallback? onBack;
  final Widget body;
  final Widget? footer;

  @override
  State<MagicTodoScaffold> createState() => _MagicTodoScaffoldState();
}

class _MagicTodoScaffoldState extends State<MagicTodoScaffold> {
  var _palette = DashboardPaletteType.forestGlow;
  DashboardThemeStyle? _style;

  @override
  Widget build(BuildContext context) {
    final storage = HiveService.instance;
    try {
      final palette = storage.getDashboardPalette();
      _style =
          DashboardThemeStyle.of(storage.getDashboardTheme(), palette: palette);
      _palette = palette;
    } catch (_) {
      // Keep the current wallpaper available while the checklist or save recovers.
    }
    final scheme = Theme.of(context).colorScheme;

    return DashboardWallpaperBackground(
      palette: _palette,
      style: _style ??
          DashboardThemeStyle.of(
            Theme.of(context).brightness == Brightness.dark
                ? DashboardThemeType.dark
                : DashboardThemeType.light,
            palette: _palette,
          ),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: Text(widget.title),
          automaticallyImplyLeading: false,
          leading: BackButton(onPressed: widget.onBack),
          backgroundColor: scheme.surface,
          foregroundColor: scheme.onSurface,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
        ),
        body: SafeArea(
            top: false, bottom: widget.footer == null, child: widget.body),
        bottomNavigationBar: widget.footer == null
            ? null
            : Material(
                color: scheme.surface,
                child: SafeArea(
                  top: false,
                  minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1020),
                      child: widget.footer,
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

class MagicPanel extends StatelessWidget {
  const MagicPanel({
    super.key,
    required this.child,
    this.highlight = false,
    this.padding = 18,
  });

  final Widget child;
  final bool highlight;
  final double padding;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: highlight ? colors.primaryContainer : colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: EdgeInsets.all(padding), child: child),
    );
  }
}
