import 'package:material_ui/material_ui.dart';

import '../fluttertemplates/ai/voice_assistant.dart';
import '../models/task_model.dart';
import '../models/voice_task_draft.dart';
import '../services/hive_service.dart';
import '../services/local_recovery.dart';
import '../services/offline_voice_service.dart';
import '../services/recovery_diagnostics.dart';
import '../services/voice_task_parser.dart';
import '../services/voice_task_service.dart';
import '../widgets/quick_add_task_dialog.dart';

class VoiceTasksScreen extends StatefulWidget {
  final HiveService hiveService;
  final VoiceCapture? capture;
  final VoiceTaskService? taskService;
  const VoiceTasksScreen(
      {super.key, required this.hiveService, this.capture, this.taskService});

  @override
  State<VoiceTasksScreen> createState() => _VoiceTasksScreenState();
}

class _VoiceTasksScreenState extends State<VoiceTasksScreen> {
  final _transcript = TextEditingController();
  late final VoiceTaskService _tasks;
  List<VoiceTaskDraft> _drafts = [];
  final _selected = <String, String>{};
  final _saved = <String>{};
  String? _error;
  bool _saving = false;
  bool _voiceBusy = false;

  @override
  void initState() {
    super.initState();
    _tasks = widget.taskService ?? VoiceTaskService(widget.hiveService);
  }

  Future<void> _acceptTranscript(String text) async {
    _transcript.text = text;
    _analyse();
    if (_drafts.length == 1 && _drafts.single.action == VoiceTaskAction.add) {
      await _review(_drafts.single);
    }
  }

  void _analyse() {
    FocusScope.of(context).unfocus();
    try {
      final drafts =
          VoiceTaskParser().parse(_transcript.text, now: DateTime.now());
      _selected.clear();
      for (final draft
          in drafts.where((draft) => draft.action != VoiceTaskAction.add)) {
        final matches = _tasks.matches(draft.target);
        if (matches.length == 1) _selected[draft.id] = matches.single.id;
      }
      setState(() {
        _drafts = drafts;
        _error = null;
      });
    } catch (error) {
      setState(() {
        _drafts = [];
        _error = _message(error);
      });
    }
  }

  Future<void> _review(VoiceTaskDraft draft) async {
    if (_saving || _saved.contains(draft.id)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      Task? source;
      if (draft.action != VoiceTaskAction.add) {
        final candidates = _tasks.tasks
            .where((task) => task.id == _selected[draft.id])
            .toList();
        if (candidates.length != 1) {
          setState(() =>
              _error = 'Select the exact task before reviewing this command.');
          return;
        }
        source = candidates.single;
      }
      final fingerprint = source == null ? null : _tasks.fingerprint(source);
      final preview =
          _tasks.preview(draft, source: source, now: DateTime.now());
      Future<void> apply(Task reviewed) async {
        if (!mounted) throw StaleTaskReference();
        await _tasks.apply(draft, reviewed,
            source: source, expectedFingerprint: fingerprint);
      }

      if (source?.repeatTask == true &&
          draft.action == VoiceTaskAction.complete) {
        final confirm = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
                  title: const Text('Complete today’s occurrence?'),
                  content: Text(source!.task),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('Confirm completion')),
                  ],
                ));
        if (confirm != true || !mounted) return;
        await apply(preview);
      } else {
        final reviewed = await showTaskFormDialog(
          context,
          date: preview.dueDate,
          initialTask: preview,
          title: 'Review voice ${draft.action.name}',
          reviewNotes: draft.notes,
          actionLabel: draft.action == VoiceTaskAction.complete
              ? 'Confirm completion'
              : 'Save task',
          onSave: apply,
        );
        if (reviewed == null) return;
      }
      if (mounted) setState(() => _saved.add(draft.id));
    } catch (error, stackTrace) {
      recordRecoveryFailure('voice.task.review', error, stackTrace);
      if (mounted) {
        setState(() => _error = localWriteMessage(
            error, 'Could not save this command. Review it and try again.'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _message(Object error) {
    if (error is FormatException) return error.message;
    if (error is StateError) return error.message;
    return 'Voice input could not finish. Check microphone access and the offline model, or type your command.';
  }

  @override
  void dispose() {
    _transcript.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = !_voiceBusy && !_saving;
    final recordingSupported =
        widget.capture != null || OfflineVoiceService.recordingSupported;
    return PopScope(
        canPop: !_saving,
        child: Scaffold(
          appBar: AppBar(
              title: Text(recordingSupported
                  ? 'Offline voice tasks'
                  : 'Typed task commands')),
          body: Center(
              child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(padding: const EdgeInsets.all(16), children: [
              if (recordingSupported) ...[
                const Text(
                    'Record in Hindi, English, or both. Audio stays on this device.'),
                const SizedBox(height: 16),
              ],
              VoiceAssistant(
                capture: widget.capture,
                enabled: !_saving,
                onBusyChanged: (busy) => setState(() => _voiceBusy = busy),
                onTranscript: _acceptTranscript,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _transcript,
                enabled: ready,
                minLines: 3,
                maxLines: 7,
                decoration: InputDecoration(
                  labelText: recordingSupported ? 'Transcript' : 'Task command',
                  hintText: recordingSupported
                      ? 'Type or edit your command'
                      : 'Type a task command',
                ),
                onChanged: (_) {
                  if (_drafts.isNotEmpty || _error != null) {
                    setState(() {
                      _drafts = [];
                      _error = null;
                    });
                  }
                },
              ),
              const SizedBox(height: 8),
              const ExpansionTile(
                tilePadding: EdgeInsets.zero,
                expandedAlignment: AlignmentDirectional.centerStart,
                title: Text('Command examples'),
                children: [
                  Text(
                      'Examples: “Add study Python tomorrow at 6 pm for ten minutes.”\n'
                      '“कल शाम छह बजे Python पढ़ना दस मिनट के लिए जोड़ो।”\n'
                      '“Rename study Python to practise Python.”\n'
                      '“Edit practise Python for twenty five minutes.”\n'
                      '“Complete practise Python” or “Python पढ़ना पूरा कर दो।”\n'
                      'For steps: “Add launch project with steps plan, build, test.”\n'
                      'Use separate lines or semicolons for multiple commands.'),
                ],
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                  onPressed: ready ? _analyse : null,
                  icon: const Icon(Icons.playlist_add_check),
                  label: const Text('Analyse command')),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(error,
                        key: const ValueKey('voice_error'),
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  ),
                ),
              if (_drafts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 16, bottom: 4),
                  child: Semantics(
                    header: true,
                    liveRegion: true,
                    child: Text('Review commands',
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                ),
              ..._drafts.map((draft) => _draftCard(draft, ready)),
            ]),
          )),
        ));
  }

  Widget _draftCard(VoiceTaskDraft draft, bool ready) {
    final saved = _saved.contains(draft.id);
    final tasks = _tasks.tasks;
    final date = draft.date?.toIso8601String().split('T').first;
    final action = draft.action.name;
    final actionLabel = '${action[0].toUpperCase()}${action.substring(1)}';
    return Card(
      key: ValueKey(draft.id),
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  '$actionLabel · ${draft.title.isEmpty ? draft.target : draft.title}',
                  style: Theme.of(context).textTheme.titleMedium),
              if (date != null) Text('Date: $date'),
              if (draft.hour != null)
                Text(
                    'Time: ${draft.hour.toString().padLeft(2, '0')}:${draft.minute.toString().padLeft(2, '0')}'),
              if (draft.minutes != null)
                Text('Spoken duration: ${draft.minutes} minutes'),
              for (final step in draft.steps) Text('• $step'),
              for (final note in draft.notes)
                Padding(
                    padding: const EdgeInsets.only(top: 6), child: Text(note)),
              if (draft.action != VoiceTaskAction.add) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey('target-${draft.id}'),
                  isExpanded: true,
                  initialValue:
                      tasks.any((task) => task.id == _selected[draft.id])
                          ? _selected[draft.id]
                          : null,
                  decoration: const InputDecoration(
                      labelText: 'Confirm the task to change',
                      border: OutlineInputBorder()),
                  items: tasks
                      .map((task) => DropdownMenuItem(
                            value: task.id,
                            child: Text(
                                '${task.task} • ${task.dueDate.toIso8601String().split('T').first}${task.repeatTask ? ' • Routine' : ''}',
                                overflow: TextOverflow.ellipsis),
                          ))
                      .toList(),
                  onChanged: ready && !saved
                      ? (id) => setState(() {
                            if (id != null) _selected[draft.id] = id;
                          })
                      : null,
                ),
              ],
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: ready && !saved ? () => _review(draft) : null,
                icon: Icon(saved ? Icons.check : Icons.edit_note),
                label: Text(saved ? 'Saved' : 'Review and save'),
              ),
            ],
          )),
    );
  }
}
