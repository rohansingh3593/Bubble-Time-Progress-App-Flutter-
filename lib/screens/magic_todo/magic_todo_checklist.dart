import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/task_model.dart';
import '../../models/task_step.dart';
import '../../services/hive_service.dart';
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
  String? _error;

  Future<void> _save(Future<void> Function() write) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await write();
    } catch (_) {
      if (mounted) _error = 'Could not save this update. Try again.';
    } finally {
      if (mounted) setState(() => _saving = false);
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
                final task = widget.storage.findStoredTask(widget.taskId);
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 640),
                        child: task == null
                            ? const MagicPanel(
                                child:
                                    Text('This task is no longer available.'),
                              )
                            : _checklist(context, task),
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
                    onPressed: _saving ? null : () => _edit(task),
                    icon: const Icon(Icons.edit_outlined),
                    label: const Text('Edit task'),
                  ),
                  TextButton.icon(
                    onPressed: _saving
                        ? null
                        : () => widget.openSuggestions(context, task),
                    icon: const Icon(Icons.auto_awesome_outlined),
                    label: const Text('Suggestions'),
                  ),
                  if (canFocusTask(widget.storage, task) &&
                      (steps.isEmpty || pending.isNotEmpty))
                    TextButton.icon(
                      onPressed: _saving
                          ? null
                          : () => openSavedMagicFocus(
                              context, widget.storage, task),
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
                const LinearProgressIndicator(semanticsLabel: 'Saving update'),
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
                            node.depth < 2 &&
                            steps.length < 50)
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
