import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/task_model.dart';
import '../../models/task_step.dart';
import '../../services/magic_todo.dart';
import '../../services/hive_service.dart';
import '../../services/local_recovery.dart';
import '../../services/task_checklist_export.dart';
import '../../utils/task_time_utils.dart';
import '../../widgets/quick_add_task_dialog.dart';
import '../../widgets/task_completion.dart';
import 'magic_saved_focus.dart';
import 'magic_todo_layout.dart';

class MagicTodoChecklist extends StatefulWidget {
  const MagicTodoChecklist({
    super.key,
    required this.taskId,
    required this.storage,
    required this.openSuggestions,
  });

  final String taskId;
  final HiveService storage;
  final Future<void> Function(BuildContext context, Task task,
      {TaskStep? breakdownTarget}) openSuggestions;

  @override
  State<MagicTodoChecklist> createState() => _MagicTodoChecklistState();
}

class _MagicTodoChecklistState extends State<MagicTodoChecklist> {
  bool _saving = false;
  bool _opening = false;
  bool _saveSlow = false;
  Timer? _saveDeadline;
  String? _error;

  Future<void> _save(Future<void> Function() write) async {
    if (_saving || _opening) return;
    setState(() {
      _saving = true;
      _saveSlow = false;
      _error = null;
    });
    _saveDeadline = Timer(const Duration(seconds: 10), () {
      setState(() => _saveSlow = true);
    });
    try {
      await write();
    } catch (error) {
      if (mounted) {
        _error = localWriteMessage(error,
            'Could not save this update. Check local storage and try again.');
      }
    } finally {
      _saveDeadline?.cancel();
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _saveDeadline?.cancel();
    super.dispose();
  }

  Future<void> _open(Future<void> Function() show) async {
    if (_opening || _saving) return;
    _opening = true;
    try {
      await show();
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            'Could not open this task action. Return to the latest task and try again.');
      }
    } finally {
      _opening = false;
    }
  }

  Future<void> _edit(Task task) => showTaskFormDialog(
        context,
        date: task.dueDate,
        initialTask: task,
        title: 'Edit task',
        actionLabel: 'Save task',
        inferPhaseStatus: false,
        onSave: (updated) => widget.storage.saveTaskChanges(task, updated),
      );

  void _back() {
    if (!_saving) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _back},
        child: Focus(
          autofocus: true,
          skipTraversal: true,
          includeSemantics: false,
          child: MagicTodoScaffold(
            title: 'Magic Todo',
            onBack: _back,
            body: ValueListenableBuilder(
              valueListenable: widget.storage.getBoxListenable(),
              builder: (context, _, __) {
                Widget content;
                try {
                  final task = widget.storage.findStoredTask(widget.taskId);
                  content = task == null
                      ? const MagicPanel(
                          child: Text('This task is no longer available.'))
                      : _checklist(context, task);
                } catch (_) {
                  content = MagicPanel(
                      child: Column(children: [
                    const Text(
                        'Could not read this checklist. Check local storage or reopen Momentum.'),
                    TextButton(
                      onPressed: () => setState(() {}),
                      child: const Text('Reload checklist'),
                    ),
                  ]));
                }
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 640),
                        child: content,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _checklist(BuildContext context, Task task) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final steps = taskSteps(task);
    final tree = taskStepTree(steps);
    final leaves = taskLeafSteps(steps).map((step) => step.id).toSet();
    final active = steps
        .where((step) => leaves.contains(step.id) && !step.isCancelled)
        .toList();
    final pending = active.where((step) => !step.isCompleted).toList();
    final completed = taskCompleted(task);
    final future = DateUtils.dateOnly(task.dueDate)
        .isAfter(DateUtils.dateOnly(DateTime.now()));
    final cancelled = task.status.trim().toLowerCase() == 'cancelled';
    final canCheck = !task.repeatTask && !future && !cancelled;
    final progress = active.isEmpty
        ? 'No active subtasks'
        : '${active.length - pending.length} of ${active.length} '
            '${active.length == 1 ? 'subtask' : 'subtasks'} complete';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MagicPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Saved checklist', style: text.labelLarge),
              const SizedBox(height: 4),
              Semantics(
                header: true,
                child: Text(task.task, style: text.headlineSmall),
              ),
              const SizedBox(height: 12),
              Semantics(liveRegion: true, child: Text(progress)),
              if (active.isNotEmpty) ...[
                const SizedBox(height: 8),
                TweenAnimationBuilder<double>(
                  tween: Tween(
                    end: (active.length - pending.length) / active.length,
                  ),
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                  builder: (context, value, _) => LinearProgressIndicator(
                    value: value,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(4),
                    semanticsLabel: progress,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  cancelled
                      ? 'Task cancelled'
                      : completed
                          ? 'Task complete'
                          : future
                              ? 'Check off subtasks on the task date.'
                              : pending.isEmpty
                                  ? 'Ready to mark the task complete.'
                                  : 'Check off subtasks as you go.',
                  style: text.bodyMedium,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  TextButton.icon(
                    onPressed: _saving ? null : () => _open(() => _edit(task)),
                    icon: const Icon(Icons.edit_outlined),
                    label: const Text('Edit task'),
                  ),
                  TextButton.icon(
                    onPressed: _saving
                        ? null
                        : () => _open(() => showDialog<void>(
                              context: context,
                              builder: (_) =>
                                  _ChecklistExportDialog(task: task),
                            )),
                    icon: const Icon(Icons.file_download_outlined),
                    label: const Text('Export checklist'),
                  ),
                  TextButton.icon(
                    onPressed: _saving
                        ? null
                        : () =>
                            _open(() => widget.openSuggestions(context, task)),
                    icon: const Icon(Icons.auto_awesome_outlined),
                    label: const Text('Suggestions'),
                  ),
                  if (canFocusTask(widget.storage, task) &&
                      (steps.isEmpty || pending.isNotEmpty))
                    TextButton.icon(
                      onPressed: _saving
                          ? null
                          : () => _open(() => openSavedMagicFocus(
                              context, widget.storage, task)),
                      icon: const Icon(Icons.timer_outlined),
                      label: Text(
                          widget.storage.magicFocusCheckpoint?.taskId == task.id
                              ? 'Resume focus'
                              : 'Focus'),
                    ),
                ],
              ),
              if (_saving) ...[
                const SizedBox(height: 8),
                if (_saveSlow)
                  Semantics(
                    liveRegion: true,
                    child: const Text(
                        'Momentum is still checking whether the update was saved.'),
                  )
                else
                  const LinearProgressIndicator(
                      semanticsLabel: 'Saving update'),
              ],
              if (_error case final error?)
                Semantics(
                  liveRegion: true,
                  child: Text(error, style: TextStyle(color: colors.error)),
                ),
            ],
          ),
        ),
        if (task.magicEstimate case final estimate?) ...[
          const SizedBox(height: 12),
          MagicPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Time estimate', style: text.titleMedium),
                Text(
                    '${estimate.low} min low ? ${estimate.likely} min likely ? ${estimate.high} min high'),
                Text(estimate.assumptions),
                Text(estimate.uncertainty),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        MagicPanel(
          padding: 0,
          child: steps.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Add subtasks with Edit task or Suggestions.'),
                )
              : Column(
                  children: tree.map((node) {
                    final step = node.step;
                    final leaf = leaves.contains(step.id);
                    final metadata = [
                      if (step.isCancelled) 'Cancelled',
                      if (leaf)
                        '${step.isCompleted ? step.recordedMinutes : step.minutes} min',
                      if (step.description.trim().isNotEmpty) step.description,
                    ].join(' · ');
                    if (!leaf) {
                      return ListTile(
                        contentPadding: EdgeInsetsDirectional.only(
                            start: 12 + 16.0 * node.depth, end: 12),
                        title: Text(step.name, style: text.titleSmall),
                        subtitle: metadata.isEmpty ? null : Text(metadata),
                      );
                    }
                    return Row(
                      children: [
                        Expanded(
                            child: CheckboxListTile(
                          key: ValueKey(step.id),
                          value: step.isCompleted,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(step.name),
                          subtitle: Text(metadata),
                          contentPadding: EdgeInsetsDirectional.only(
                              start: 12 + 16.0 * node.depth, end: 12),
                          onChanged: _saving || !canCheck || step.isCancelled
                              ? null
                              : (checked) => _save(
                                  () => widget.storage.setTaskStepCompleted(
                                        task,
                                        step.id,
                                        checked == true,
                                      )),
                        )),
                        if (!_saving &&
                            !completed &&
                            !step.isCompleted &&
                            !step.isCancelled &&
                            canBreakDownMagicStep(
                                depth: node.depth, stepCount: steps.length))
                          IconButton(
                            tooltip: 'Break down ${step.name} further',
                            onPressed: () => widget.openSuggestions(
                                context, task,
                                breakdownTarget: step),
                            icon: const Icon(Icons.account_tree_outlined),
                          ),
                      ],
                    );
                  }).toList(),
                ),
        ),
        if (canCheck) ...[
          const SizedBox(height: 12),
          MagicPanel(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.icon(
                onPressed: _saving || (!completed && pending.isNotEmpty)
                    ? null
                    : () => _save(() async {
                          await changeTaskCompletion(context, widget.storage,
                              task, task.dueDate, !completed);
                        }),
                icon: Icon(completed ? Icons.undo : Icons.check),
                label: Text(completed ? 'Reopen task' : 'Complete task'),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _ChecklistExportDialog extends StatefulWidget {
  const _ChecklistExportDialog({required this.task});

  final Task task;

  @override
  State<_ChecklistExportDialog> createState() => _ChecklistExportDialogState();
}

class _ChecklistExportDialogState extends State<_ChecklistExportDialog> {
  ChecklistExportFormat _format = ChecklistExportFormat.markdown;
  bool _busy = false;
  String? _status;

  Future<void> _export(String content, {required bool copy}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    String? status;
    try {
      if (copy) {
        await Clipboard.setData(ClipboardData(text: content));
        status = 'Checklist copied.';
      } else if (await saveChecklistFile(_format, content)) {
        status = kIsWeb
            ? 'Checklist download requested.'
            : 'Checklist file exported.';
      }
    } catch (_) {
      status = copy
          ? 'Could not copy. Select the preview text to copy it manually.'
          : 'Could not save the file. Try again or copy the checklist.';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = status;
    });
  }

  @override
  Widget build(BuildContext context) {
    final content = exportTaskChecklist(widget.task, _format);
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        title: const Text('Export checklist'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<ChecklistExportFormat>(
              initialValue: _format,
              decoration: const InputDecoration(labelText: 'Format'),
              items: [
                for (final format in ChecklistExportFormat.values)
                  DropdownMenuItem(value: format, child: Text(format.label)),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                        _format = value!;
                        _status = null;
                      }),
            ),
            const SizedBox(height: 12),
            Text(_format.details),
            if (!canSaveChecklistFile)
              const Text('Copy the checklist to save it on this platform.'),
            const SizedBox(height: 12),
            if (_busy) const LinearProgressIndicator(),
            if (_status case final status?)
              Semantics(liveRegion: true, child: Text(status)),
            const SizedBox(height: 8),
            SelectableText(content),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
          TextButton(
            onPressed: _busy ? null : () => _export(content, copy: true),
            child: const Text('Copy checklist'),
          ),
          if (canSaveChecklistFile)
            FilledButton(
              onPressed: _busy ? null : () => _export(content, copy: false),
              child: const Text('Save file'),
            ),
        ],
      ),
    );
  }
}
