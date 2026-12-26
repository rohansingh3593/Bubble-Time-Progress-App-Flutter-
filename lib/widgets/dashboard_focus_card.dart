import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/hive_service.dart';

class DashboardFocusCard extends StatefulWidget {
  const DashboardFocusCard({super.key, required this.store});

  final HiveService store;

  @override
  State<DashboardFocusCard> createState() => _DashboardFocusCardState();
}

class _DashboardFocusCardState extends State<DashboardFocusCard> {
  Timer? _tick;
  bool _busy = false;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _control(String action, int revision, [int? seconds]) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.store
          .localWebTimer(action, revision, seconds, () => mounted);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Timer could not be updated. Try again.')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: widget.store.getBoxListenable(),
      builder: (context, _, __) {
        _tick?.cancel();
        if (!widget.store.localWebAllowed) return const SizedBox.shrink();
        final current = widget.store.dashboardFocus;
        if (current.running) {
          _tick = Timer(const Duration(seconds: 1), () => setState(() {}));
        }
        final action = current.running ? 'pause' : 'start';
        final label = current.running
            ? 'Pause'
            : current.remaining > 0 && current.remaining < current.duration
                ? 'Resume'
                : 'Start';
        final minutes = (current.remaining ~/ 60).toString().padLeft(2, '0');
        final seconds = (current.remaining % 60).toString().padLeft(2, '0');
        final text = Theme.of(context).textTheme;
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Focus timer', style: text.titleMedium),
                const SizedBox(height: 8),
                Text('$minutes:$seconds', style: text.headlineLarge),
                if (current.remaining == 0) const Text('Session complete'),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: 1 - current.remaining / current.duration,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final preset in DashboardFocus.presets)
                      ChoiceChip(
                        label: Text('${preset ~/ 60} min'),
                        selected: current.duration == preset,
                        onSelected: current.running || _busy
                            ? null
                            : (selected) {
                                if (selected) {
                                  _control('reset', current.revision, preset);
                                }
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _control(action, current.revision),
                      icon: Icon(
                          current.running ? Icons.pause : Icons.play_arrow),
                      label: Text(label),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _control('reset', current.revision),
                      child: const Text('Reset'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
