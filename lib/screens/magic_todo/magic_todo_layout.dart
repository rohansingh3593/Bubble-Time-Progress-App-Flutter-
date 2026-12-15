import 'package:material_ui/material_ui.dart';

import '../../constants/dashboard_themes.dart';
import '../../services/hive_service.dart';
import '../../widgets/dashboard_wallpaper_background.dart';

class MagicTodoScaffold extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final storage = HiveService.instance;
    final palette = storage.getDashboardPalette();
    final style = DashboardThemeStyle.of(
      storage.getDashboardTheme(),
      palette: palette,
    );
    final scheme = Theme.of(context).colorScheme;

    return DashboardWallpaperBackground(
      palette: palette,
      style: style,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: Text(title),
          automaticallyImplyLeading: false,
          leading: BackButton(onPressed: onBack),
          backgroundColor: scheme.surface,
          foregroundColor: scheme.onSurface,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
        ),
        body: SafeArea(top: false, bottom: footer == null, child: body),
        bottomNavigationBar: footer == null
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
                      child: footer,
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
