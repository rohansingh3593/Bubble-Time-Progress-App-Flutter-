import 'package:material_ui/material_ui.dart';

import '../services/hive_service.dart';
import '../services/local_recovery.dart';
import '../utils/calendar_dates.dart';
import '../widgets/dashboard_focus_card.dart';
import '../widgets/dashboard_wallpaper_background.dart';

/// This screen works with the local Hive box even when Local Web is stopped.
class DailyTrackersView extends StatefulWidget {
  const DailyTrackersView({super.key, required this.store});

  final HiveService store;

  @override
  State<DailyTrackersView> createState() => _DailyTrackersViewState();
}

class _DailyTrackersViewState extends State<DailyTrackersView> {
  static const _moods = ['Rough', 'Low', 'Okay', 'Good', 'Great'];
  DateTime _day = clampCalendarDate(DateTime.now());
  bool _saving = false;

  Future<void> _pickDay() async {
    final day = await showDatePicker(
      context: context,
      initialDate: _day,
      firstDate: firstCalendarDate,
      lastDate: lastCalendarDate,
    );
    if (day != null && mounted) setState(() => _day = day);
  }

  Future<void> _save(String field, int? value, int? expected) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.store.localWebUpdateWellness(
        _day,
        field,
        value,
        expected,
        () => mounted,
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(localWriteMessage(error,
                'Could not update this tracker. Check the latest value and retry.'))),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _dayPicker() => Card(
        child: Row(children: [
          IconButton(
            tooltip: 'Previous day',
            onPressed: _day.isAfter(firstCalendarDate)
                ? () => setState(() => _day = addCalendarDays(_day, -1))
                : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Expanded(
            child: TextButton(
              onPressed: _pickDay,
              child: Text(
                  MaterialLocalizations.of(context).formatFullDate(_day),
                  textAlign: TextAlign.center),
            ),
          ),
          IconButton(
            tooltip: 'Next day',
            onPressed: _day.isBefore(lastCalendarDate)
                ? () => setState(() => _day = addCalendarDays(_day, 1))
                : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ]),
      );

  Widget _trackers(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final Map<String, dynamic> data;
    try {
      data = widget.store.localWebWellness(_day);
    } on StateError {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text('Unable to load daily trackers for this date.'),
        ),
      );
    }
    final water = data['water'] as int;
    final mood = data['mood'] as int?;
    final energy = data['energy'] as int;
    final note = data['note'] as String;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Water', style: text.titleMedium),
            Row(children: [
              IconButton(
                tooltip: 'Remove a glass',
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: _saving || water == 0
                    ? null
                    : () => _save('water', water - 1, water),
              ),
              Expanded(
                child: Text('$water of 8 glasses', textAlign: TextAlign.center),
              ),
              IconButton(
                tooltip: 'Add a glass',
                icon: const Icon(Icons.add_circle_outline),
                onPressed: _saving || water == 8
                    ? null
                    : () => _save('water', water + 1, water),
              ),
            ]),
            LinearProgressIndicator(value: water / 8),
            const SizedBox(height: 16),
            Text('Mood', style: text.titleMedium),
            Wrap(spacing: 6, children: [
              for (final (index, label) in _moods.indexed)
                ChoiceChip(
                  label: Text(label),
                  selected: mood == index,
                  onSelected: _saving
                      ? null
                      : (on) => _save('mood', on ? index : null, mood),
                ),
            ]),
            const SizedBox(height: 12),
            Text('Energy', style: text.titleMedium),
            Wrap(spacing: 6, children: [
              for (var level = 1; level <= 5; level++)
                ChoiceChip(
                  label: Text('$level'),
                  selected: energy == level,
                  onSelected: _saving
                      ? null
                      : (on) => _save('energy', on ? level : 0, energy),
                ),
            ]),
            const SizedBox(height: 12),
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Daily note'),
              subtitle: Text(note.isEmpty ? 'Write a note' : note,
                  maxLines: 4, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () => showDialog<void>(
                context: context,
                builder: (_) =>
                    _NoteEditor(store: widget.store, day: _day, note: note),
              ),
            ),
            Text(
                'These trackers and notes are visible to your paired laptop. '
                'Your private Journal stays on this device.',
                style: text.bodySmall),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shared = DashboardWallpaperBackground.isPresent(context);
    return Scaffold(
      backgroundColor: shared ? Colors.transparent : null,
      appBar: AppBar(
        backgroundColor: shared ? Colors.transparent : null,
        title: const Text('Daily trackers'),
        actions: [
          IconButton(
            tooltip: 'Today',
            icon: const Icon(Icons.today_outlined),
            onPressed: () =>
                setState(() => _day = clampCalendarDate(DateTime.now())),
          ),
        ],
      ),
      body: ValueListenableBuilder(
        valueListenable: widget.store.getBoxListenable(),
        builder: (context, _, __) => Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ListView(
              padding: const EdgeInsets.all(12),
              children: widget.store.localWebAllowed
                  ? [
                      _dayPicker(),
                      _trackers(context),
                      DashboardFocusCard(store: widget.store),
                    ]
                  : const [
                      Card(
                          child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('Daily trackers require a local-only build '
                            'and an unlinked database with no pending cloud changes.'),
                      )),
                    ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A remote note edit never replaces the text currently being typed.
class _NoteEditor extends StatefulWidget {
  const _NoteEditor(
      {required this.store, required this.day, required this.note});

  final HiveService store;
  final DateTime day;
  final String note;

  @override
  State<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<_NoteEditor> {
  late final _text = TextEditingController(text: widget.note);
  late String _original = widget.note;
  bool _saving = false;
  String? _error;
  String? _latest;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    // HTML maxlength and the shared store count UTF-16 units, while the
    // Flutter TextField counter normally counts grapheme clusters.
    if (_text.text.length > LocalWebWellness.noteLimit) {
      setState(() => _error = 'Shorten the note before saving.');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.store.localWebUpdateWellness(
          widget.day, 'note', _text.text, _original, () => mounted);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = localWriteMessage(error, 'Could not save. Please try again.');
        if (error case DailyTrackerChanged(current: String latest)) {
          _latest = latest;
          _error = 'The note changed elsewhere. Your draft is still here.';
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Daily note'),
        scrollable: true,
        content: SizedBox(
          width: 440,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: _text,
              autofocus: true,
              enabled: !_saving,
              minLines: 3,
              maxLines: 8,
              onChanged: (_) => setState(() {
                if (_latest == null) _error = null;
              }),
              decoration: InputDecoration(
                labelText: 'Your note',
                errorText: _error,
                errorMaxLines: 4,
                counterText:
                    '${_text.text.length}/${LocalWebWellness.noteLimit}',
              ),
              maxLength: LocalWebWellness.noteLimit,
            ),
            if (_latest case final latest?) ...[
              const Text('Latest saved note'),
              SelectableText(latest.isEmpty ? '(Empty)' : latest),
              TextButton(
                  onPressed: () => setState(() {
                        _original = latest;
                        _text.text = latest;
                        _latest = null;
                        _error = null;
                      }),
                  child: const Text('Load saved note')),
            ],
          ]),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
              onPressed: _saving || _latest != null ? null : _submit,
              child: const Text('Save note')),
        ],
      );
}
