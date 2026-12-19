import 'package:material_ui/material_ui.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'main.dart' as app;
import 'services/hive_service.dart';
import 'services/recovery_import_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await app
      .runWithMomentumStorage(() => const MaterialApp(home: RecoveryScreen()));
}

class RecoveryScreen extends StatefulWidget {
  const RecoveryScreen({super.key});
  @override
  State<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends State<RecoveryScreen> {
  static const _alreadyImported =
      'This bundle was already imported. Your restored records and archive are preserved.';
  final controller = TextEditingController();
  String result = 'Paste reviewed JSON. Your old app is not accessed.';
  bool busy = false;

  RecoveryImportService get service =>
      RecoveryImportService(Hive.box<List>('tasksBox'));

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Momentum Recovery')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          const Text(
              'Tasks and journals are imported. Other reviewed sections are archived only.'),
          Expanded(
              child: TextField(
            controller: controller,
            maxLines: null,
            expands: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration:
                const InputDecoration(labelText: 'Reviewed import JSON'),
          )),
          Text(result),
          Wrap(spacing: 8, children: [
            OutlinedButton(
                onPressed: busy
                    ? null
                    : () {
                        try {
                          final rows =
                              RecoveryImportService.parse(controller.text);
                          if (service.plan(controller.text).isEmpty) {
                            setState(() => result = _alreadyImported);
                            return;
                          }
                          final summary = rows.entries
                              .map((entry) =>
                                  '${entry.key}: ${entry.value.length}')
                              .join(', ');
                          setState(() => result = 'Validated: $summary');
                        } catch (e) {
                          setState(() => result = 'Validation failed: $e');
                        }
                      },
                child: const Text('Validate')),
            FilledButton(
                onPressed: busy
                    ? null
                    : () async {
                        final input = controller.text;
                        try {
                          if (service.plan(input).isEmpty) {
                            setState(() => result = _alreadyImported);
                            return;
                          }
                          final confirmed = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title:
                                  const Text('Import into recovery app only?'),
                              content: const Text(
                                  'Existing IDs and journal dates cannot be overwritten. Keep your old app installed.'),
                              actions: [
                                TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('Cancel')),
                                TextButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text('Import')),
                              ],
                            ),
                          );
                          if (confirmed != true || !mounted) return;
                          setState(() => busy = true);
                          await service.importReviewed(input);
                          try {
                            await HiveService.instance
                                .refreshProductivitySnapshotsFromTasks(
                                    onlyMissing: true);
                          } catch (_) {
                            if (mounted) {
                              setState(() => result =
                                  'Import saved. Restart Momentum to refresh productivity totals.');
                            }
                            return;
                          }
                          if (mounted) {
                            setState(() => result =
                                'Imported into recovery app. Verify against original.');
                          }
                        } catch (e) {
                          if (mounted) {
                            setState(() => result = 'Import failed: $e');
                          }
                        } finally {
                          if (mounted) setState(() => busy = false);
                        }
                      },
                child: const Text('Import')),
            TextButton(
                onPressed: busy
                    ? null
                    : () =>
                        runApp(app.MyApp(hiveService: HiveService.instance)),
                child: const Text('Open Momentum')),
          ]),
        ]),
      ),
    );
  }
}
