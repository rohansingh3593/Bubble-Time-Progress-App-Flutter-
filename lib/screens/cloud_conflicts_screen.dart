import 'package:material_ui/material_ui.dart';

import '../constants/dashboard_themes.dart';
import '../services/hive_service.dart';
import '../widgets/dashboard_wallpaper_background.dart';

class CloudConflictsScreen extends StatelessWidget {
  const CloudConflictsScreen({super.key, required this.service});

  final HiveService service;

  @override
  Widget build(BuildContext context) => _ConflictScaffold(
        service: service,
        title: 'Sync conflicts',
        child: ValueListenableBuilder(
          valueListenable: service.getBoxListenable(),
          builder: (context, _, __) {
            final conflicts = service.cloudTaskConflicts;
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (conflicts.isEmpty)
                  const Text('No task conflicts to review.'),
                for (final conflict in conflicts)
                  Card(
                    child: ListTile(
                      title: Text(conflict.local.task),
                      subtitle: Text(conflict.remote == null
                          ? 'Deleted in the cloud'
                          : conflict.localDeleted
                              ? 'Deleted on this device'
                              : 'Edited on both sides'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () =>
                          Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) =>
                            _ConflictReview(service: service, review: conflict),
                      )),
                    ),
                  ),
              ],
            );
          },
        ),
      );
}

class _ConflictReview extends StatefulWidget {
  const _ConflictReview({required this.service, required this.review});

  final HiveService service;
  final CloudTaskConflict review;

  @override
  State<_ConflictReview> createState() => _ConflictReviewState();
}

class _ConflictReviewState extends State<_ConflictReview> {
  late CloudTaskConflict _review = widget.review;
  late Set<String> _localFields = _initialChoices(_review);
  bool _merging = false;
  bool _busy = false;
  String? _error;

  Set<String> _initialChoices(CloudTaskConflict review) => {
        for (final field in review.fields)
          if (field.locallyChanged && !field.overlaps) field.label,
      };

  Future<void> _confirm(CloudConflictDecision decision) async {
    final message = switch (decision) {
      CloudConflictDecision.keepLocal => _review.localDeleted
          ? 'Delete the reviewed task from this device and the cloud?'
          : 'Apply the local task values to the cloud?',
      CloudConflictDecision.keepRemote => _review.remote == null
          ? 'Remove the local task and accept the cloud deletion?'
          : 'Apply the cloud task values and discard the conflicting local changes?',
      CloudConflictDecision.merge =>
        'Apply the selected task values to both versions?',
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Confirm resolution'),
        content: Text(message),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Apply resolution')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service
          .resolveCloudConflict(_review, decision, localFields: _localFields);
      if (mounted) Navigator.of(context).pop();
    } on CloudSyncException catch (error) {
      if (!mounted) return;
      final latest = widget.service.cloudTaskConflicts
          .where((conflict) => conflict.id == _review.id)
          .firstOrNull;
      if (latest == null) {
        Navigator.of(context).pop();
        return;
      }
      setState(() {
        _busy = false;
        _error = error.message;
        if (!_review.isSameVersion(latest)) {
          _review = latest;
          _localFields = _initialChoices(latest);
          _merging = false;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => _ConflictScaffold(
        service: widget.service,
        title: 'Review sync conflict',
        child: ValueListenableBuilder(
          valueListenable: widget.service.cloudSyncState,
          builder: (context, _, __) {
            final online = widget.service.canResolveCloudConflicts;
            final ready = online && !_busy;
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(_review.local.task,
                    style: Theme.of(context).textTheme.titleLarge),
                if (_review.remote == null)
                  const Text(
                      'The cloud task was deleted. Accept the deletion to resolve this conflict.'),
                if (_review.localDeleted)
                  const Text(
                      'This device queued a deletion. Review the latest cloud version before deleting or restoring the task.'),
                if (!online)
                  const Text(
                      'Reconnect cloud sync in Settings to apply a resolution.'),
                if (_error case final error?)
                  Text(error,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                if (_busy) const LinearProgressIndicator(),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (_review.canKeepLocal)
                      OutlinedButton(
                        onPressed: ready
                            ? () => _confirm(CloudConflictDecision.keepLocal)
                            : null,
                        child: const Text('Keep Local'),
                      ),
                    OutlinedButton(
                      onPressed: ready
                          ? () => _confirm(CloudConflictDecision.keepRemote)
                          : null,
                      child: const Text('Keep Remote'),
                    ),
                    if (_review.canMerge)
                      FilledButton(
                        onPressed: ready
                            ? _merging
                                ? () => _confirm(CloudConflictDecision.merge)
                                : () => setState(() => _merging = true)
                            : null,
                        child: Text(_merging ? 'Review merge' : 'Merge fields'),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                for (final field in _review.fields)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(field.label,
                              style: Theme.of(context).textTheme.titleMedium),
                          if (field.overlaps &&
                              !_review.localDeleted &&
                              _review.remote != null)
                            const Text('Changed on both sides'),
                          _FieldValues(label: 'Local', values: field.local),
                          if (field.remote.isNotEmpty)
                            _FieldValues(label: 'Cloud', values: field.remote),
                          if (_merging)
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                  'Use local ${field.label.toLowerCase()}'),
                              subtitle: const Text(
                                  'Unchecked fields use the cloud value.'),
                              value: _localFields.contains(field.label),
                              onChanged: ready
                                  ? (value) {
                                      setState(() {
                                        if (value == true) {
                                          _localFields.add(field.label);
                                        } else {
                                          _localFields.remove(field.label);
                                        }
                                      });
                                    }
                                  : null,
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      );
}

class _FieldValues extends StatelessWidget {
  const _FieldValues({required this.label, required this.values});

  final String label;
  final Map<String, dynamic> values;

  String _display(String key, Object? value) => switch (value) {
        null || '' => 'None',
        true => 'Yes',
        false => 'No',
        List rows when rows.isEmpty => 'None',
        List rows => rows.whereType<Map>().map((step) {
            final indent = step['parent_id'] == null ? '' : '  ';
            final notes = step['description'];
            final details =
                notes is String && notes.isNotEmpty ? ' · $notes' : '';
            return '$indent${step['name']} · ${step['status']} · ${step['minutes']} min$details';
          }).join('\n'),
        int color when key == 'color_value' =>
          '#${color.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}',
        Object other => other.toString(),
      };

  static const _fieldLabels = {
    'due_date': 'Date',
    'start_time': 'Start',
    'end_time': 'End',
    'hour_slot': 'Hour slot',
    'estimated_minutes': 'Minutes',
    'done': 'Completed',
    'status': 'Status',
    'repeat_task': 'Repeats',
    'repeat_frequency': 'Frequency',
    'recurring_series_id': 'Series',
  };

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelLarge),
            for (final entry in values.entries)
              Text(values.length == 1
                  ? _display(entry.key, entry.value)
                  : '${_fieldLabels[entry.key]} · ${_display(entry.key, entry.value)}'),
          ],
        ),
      );
}

class _ConflictScaffold extends StatelessWidget {
  const _ConflictScaffold(
      {required this.service, required this.title, required this.child});

  final HiveService service;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: service.getBoxListenable(),
        builder: (context, _, __) {
          final palette = service.getDashboardPalette();
          final style = DashboardThemeStyle.of(service.getDashboardTheme(),
              palette: palette);
          return DashboardWallpaperBackground(
            palette: palette,
            style: style,
            overlayOpacity: style.dark ? 0.64 : 0.56,
            child: Scaffold(
              backgroundColor: Colors.transparent,
              appBar: AppBar(
                  title: Text(title), backgroundColor: Colors.transparent),
              body: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: child),
              ),
            ),
          );
        },
      );
}
