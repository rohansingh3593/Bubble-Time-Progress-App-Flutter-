import 'package:flutter/services.dart' show SystemNavigator;
import 'package:material_ui/material_ui.dart';

import '../services/hive_service.dart';
import '../services/portable_backup.dart';

class PortableBackupView extends StatefulWidget {
  const PortableBackupView({
    super.key,
    required this.service,
    this.operations,
  });

  final HiveService service;
  final PortableBackup? operations;

  @override
  State<PortableBackupView> createState() => _PortableBackupViewState();
}

enum _Action { generate, save, verify, restore }

class _PortableBackupViewState extends State<PortableBackupView>
    with WidgetsBindingObserver {
  final _input = TextEditingController();
  late final _backup = widget.operations ?? PortableBackup(widget.service);
  String? _generated;
  String? _message;
  bool _visible = false;
  bool _busy = false;
  bool _confirming = false;
  bool _restored = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _visible) {
      setState(() => _visible = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _input.dispose();
    super.dispose();
  }

  Future<bool> _confirmRestore() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: const Text('Restore on this device?'),
        content: const Text(
          'Only restore to an empty planner. Existing records cannot be '
          'merged or replaced. Keep the original app and both backups '
          'until you have checked your data on this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Choose file to restore'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _run(_Action action) async {
    if (_busy || _restored) return;
    FocusScope.of(context).unfocus();
    final key = _input.text.replaceAll(RegExp(r'\s'), '').toLowerCase();
    _input.clear();
    setState(() {
      _visible = false;
      _busy = true;
      _confirming = action == _Action.restore;
      _message = null;
    });
    try {
      if (action == _Action.generate) {
        _generated = await _backup.newKey();
        return;
      }
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) {
        _message = 'Enter all 64 characters of your recovery key.';
        return;
      }
      if (action == _Action.save && key != _generated?.toLowerCase()) {
        _message = 'The keys do not match. Check the key you recorded.';
        return;
      }
      if (action == _Action.restore && !await _confirmRestore()) {
        _message = 'Restore cancelled.';
        return;
      }
      if (!mounted) return;
      final BackupResult? result;
      if (action == _Action.save) {
        result = await _backup.savePair(key);
      } else if (action == _Action.verify) {
        result = await _backup.verify(key);
      } else {
        setState(() => _confirming = false);
        result = await _backup.restore(key);
      }
      if (result == null) {
        _message = action == _Action.save
            ? 'Both copies could not be confirmed. Keep your original data.'
            : 'File selection cancelled.';
        return;
      }
      final counts = '${result.records} records, ${result.images} images.';
      if (action == _Action.save) {
        _generated = null;
        _message = result.changedDuringExport
            ? 'Both copies verified. $counts Your planner changed while '
                'saving. Create a new backup to include the latest edits.'
            : 'Both copies verified. $counts';
      } else if (action == _Action.verify) {
        _message = 'Backup verified. $counts Your planner is unchanged.';
      } else {
        _restored = true;
        final label = result.alreadyRestored ? 'Already restored' : 'Restored';
        final message = '$label. $counts Close and reopen Momentum, then '
            'check your records and images before using this planner.';
        _message = message;
        if (mounted && !result.alreadyRestored) {
          // Discard all tabs and their cached editors after replacing data.
          Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
            MaterialPageRoute<void>(
              builder: (_) => _RestoreComplete(message: message),
            ),
            (_) => false,
          );
        }
      }
    } on FormatException {
      _message = 'Check the recovery key and backup file. The file may be '
          'damaged or incompatible.';
    } on StateError {
      _message = 'Stop Local Web and finish pending edits. Restore requires '
          'an empty planner. Keep any existing data.';
    } catch (_) {
      _message = 'Could not complete the operation. Check available storage '
          'and file access. Keep your original data and try again.';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _confirming = false;
        });
      }
    }
  }

  void _cancel() {
    _input.clear();
    setState(() {
      _generated = null;
      _visible = false;
      _message = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final generated = _generated;
    final theme = Theme.of(context).textTheme;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !_busy,
          title: const Text('Backup and restore'),
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_confirming)
                          const Text('Waiting for your confirmation.')
                        else if (_busy)
                          const LinearProgressIndicator(
                            semanticsLabel: 'Working on your backup',
                          )
                        else if (!_restored)
                          ..._controls(theme, generated),
                        if (_message != null) ...[
                          const SizedBox(height: 12),
                          Semantics(liveRegion: true, child: Text(_message!)),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _controls(TextTheme theme, String? generated) => [
        if (generated == null) ...[
          Text('Encrypted backup', style: theme.titleMedium),
          const SizedBox(height: 8),
          const Text(
            'Stop Local Web and finish editing first. Save two copies in '
            'different locations. Store the key separately from both files.',
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () => _run(_Action.generate),
            child: const Text('Create backup'),
          ),
          const Divider(height: 32),
          Text('Use a saved backup', style: theme.titleMedium),
          const SizedBox(height: 8),
          const Text(
            'Verify a file without changing your planner, or restore to '
            'an empty planner. Enter your key each time.',
          ),
        ] else ...[
          Text('Record your recovery key', style: theme.titleMedium),
          const SizedBox(height: 8),
          const Text(
            'Write down all 64 characters in order and store them privately. '
            'Momentum cannot recover a lost key. Enter the recorded key '
            'below to confirm it before choosing two save locations.',
          ),
          TextButton(
            onPressed: () => setState(() => _visible = !_visible),
            child: Text(_visible ? 'Hide key' : 'Show key'),
          ),
          if (_visible)
            Text(
              RegExp('.{8}').allMatches(generated).map((m) => m[0]).join(' '),
              style: theme.titleMedium?.copyWith(fontFamily: 'monospace'),
            ),
        ],
        const SizedBox(height: 16),
        TextField(
          controller: _input,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          keyboardType: TextInputType.visiblePassword,
          decoration: const InputDecoration(
            labelText: 'Recovery key',
            helperText: 'Spaces are optional.',
          ),
        ),
        const SizedBox(height: 12),
        if (generated == null) ...[
          OutlinedButton(
            onPressed: () => _run(_Action.verify),
            child: const Text('Verify backup'),
          ),
          TextButton(
            onPressed: () => _run(_Action.restore),
            child: const Text('Restore backup'),
          ),
        ] else ...[
          FilledButton(
            onPressed: () => _run(_Action.save),
            child: const Text('Save two copies'),
          ),
          TextButton(onPressed: _cancel, child: const Text('Cancel')),
        ],
      ];
}

class _RestoreComplete extends StatelessWidget {
  const _RestoreComplete({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: Scaffold(
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Semantics(liveRegion: true, child: Text(message)),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () => SystemNavigator.pop(),
                        child: const Text('Close Momentum'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}
