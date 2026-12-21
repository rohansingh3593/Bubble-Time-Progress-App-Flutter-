import 'package:material_ui/material_ui.dart';

import '../fluttertemplates/ai/voice_assistant.dart';
import '../models/task_model.dart';
import '../models/voice_task_draft.dart';
import '../services/offline_voice_service.dart';
import '../services/voice_task_parser.dart';
import '../services/voice_task_service.dart';

Future<({VoiceTaskDraft draft, Task preview})?> showTaskVoiceDialog(
  BuildContext context, {
  required Task task,
  required bool editing,
  required VoiceTaskService tasks,
}) =>
    showDialog(
      context: context,
      builder: (context) => _TaskVoiceDialog(
        task: task,
        editing: editing,
        tasks: tasks,
      ),
    );

class _TaskVoiceDialog extends StatefulWidget {
  const _TaskVoiceDialog({
    required this.task,
    required this.editing,
    required this.tasks,
  });

  final Task task;
  final bool editing;
  final VoiceTaskService tasks;

  @override
  State<_TaskVoiceDialog> createState() => _TaskVoiceDialogState();
}

class _TaskVoiceDialogState extends State<_TaskVoiceDialog> {
  final _transcript = TextEditingController();
  String? _error;
  bool _busy = false;

  void _useCommand() {
    try {
      final now = DateTime.now();
      final drafts = VoiceTaskParser().parse(_transcript.text, now: now);
      if (drafts.length != 1) {
        throw const FormatException('Use one command for this task at a time.');
      }
      final draft = drafts.single;
      if (widget.editing) {
        final target = _normalizeName(draft.target);
        if (draft.action != VoiceTaskAction.edit ||
            (target != 'this task' &&
                target != _normalizeName(widget.task.task))) {
          throw const FormatException(
              'Use an edit or rename command for this task.');
        }
      } else if (draft.action != VoiceTaskAction.add) {
        throw const FormatException('Use an add command to create this task.');
      }
      if (widget.task.repeatTask && draft.steps.isNotEmpty) {
        throw const FormatException('Project steps are for one-time tasks.');
      }
      final date = draft.date;
      if (date != null &&
          (date.isBefore(DateTime(2000)) || date.isAfter(DateTime(2100)))) {
        throw const FormatException('Choose a date within the task calendar.');
      }

      final preview =
          widget.tasks.preview(draft, source: widget.task, now: now);
      Navigator.of(context).pop((draft: draft, preview: preview));
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    } on StateError catch (error) {
      setState(() => _error = error.message);
    }
  }

  String _normalizeName(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  @override
  void dispose() {
    _transcript.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final recordingSupported = OfflineVoiceService.recordingSupported;
    final taskAction = widget.editing ? 'Update task' : 'Add task';
    return AlertDialog(
      title: Text(recordingSupported
          ? '$taskAction by voice'
          : '$taskAction with a command'),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            VoiceAssistant(
              onTranscript: (text) {
                _transcript.text = text;
                setState(() => _error = null);
              },
              onBusyChanged: (busy) => setState(() {
                _busy = busy;
                if (busy) _error = null;
              }),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _transcript,
              enabled: !_busy,
              minLines: 2,
              maxLines: 5,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: recordingSupported ? 'Transcript' : 'Task command',
                hintText: recordingSupported
                    ? 'Speak or type a task command'
                    : 'Type a task command',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              widget.editing
                  ? 'Try “Rename this task to Weekly review” or '
                      '“Edit this task for 25 minutes”.'
                  : 'Try “Add study Python tomorrow at 6 pm for 25 minutes”.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(error,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(recordingSupported ? 'Cancel voice input' : 'Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _useCommand,
          child: const Text('Use in task form'),
        ),
      ],
    );
  }
}
