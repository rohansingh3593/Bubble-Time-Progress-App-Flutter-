import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../models/task_model.dart';
import '../models/task_step.dart';
import '../screens/magic_todo/magic_todo_checklist.dart';
import '../screens/magic_todo/magic_saved_focus.dart';
import '../screens/magic_todo/magic_todo_screen.dart';
import '../services/hive_service.dart';
import '../services/magic_todo.dart';
import '../utils/task_time_utils.dart';

class MagicTodoTaskAction extends StatefulWidget {
  const MagicTodoTaskAction({
    super.key,
    required this.task,
    required this.storage,
    this.enabled = true,
    this.checklistLabel,
  });

  final Task task;
  final HiveService storage;
  final bool enabled;
  final String? checklistLabel;

  @override
  State<MagicTodoTaskAction> createState() => _MagicTodoTaskActionState();
}

class _MagicTodoTaskActionState extends State<MagicTodoTaskAction> {
  HiveService get storage => widget.storage;
  bool _opening = false;

  Future<void> _open(Future<void> Function() show) async {
    if (_opening) return;
    _opening = true;
    try {
      await show();
    } finally {
      _opening = false;
    }
  }

  Future<void> _openChecklist(NavigatorState navigator, Task source) =>
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => MagicTodoChecklist(
            taskId: source.id,
            storage: storage,
            openSuggestions: _suggest,
          ),
        ),
      );

  Future<void> _suggest(BuildContext context, Task source,
      {bool openChecklistAfter = false, TaskStep? breakdownTarget}) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final messenger = ScaffoldMessenger.of(context);
    final notes = taskDescriptionForEditing(source)
        .split('\n')
        .where((line) =>
            !RegExp(r'^\s*⏰ (?:Scheduled:|Schedule (?:Start|End|Bonus):)')
                .hasMatch(line))
        .join('\n')
        .trim();
    final result = await showMagicTodo(
      context,
      title: source.task,
      notes: notes,
      savedSteps: source.repeatTask ? const [] : taskSteps(source),
      minutes: taskPlannedMinutes(source),
      savedEstimate: source.magicEstimate,
      breakdownTarget: breakdownTarget,
      recoverDraft: (
        storage: storage,
        scope: 'task:${source.id}:${breakdownTarget?.id ?? ''}'
      ),
      allowBreakdown: !source.repeatTask,
      recurring: source.repeatTask,
      onFocus: canFocusTask(storage, source)
          ? () => openSavedMagicFocus(context, storage, source)
          : null,
      onApply: (change) => storage.mutateTaskByReference(source, (current) {
        if (current.repeatTask != source.repeatTask ||
            (current.task != source.task && current.task != change.title)) {
          throw const MagicApplyConflict();
        }
        final existing = taskSteps(current);
        final existingIds = existing.map((step) => step.id).toSet();
        final added = change.steps
            .where((step) => !existingIds.contains(step.id))
            .toList();
        if (added.isEmpty && change.steps.isNotEmpty) return current;
        if (added.isNotEmpty &&
            (added.length > magicRemainingSteps(existing.length) ||
                source.description != current.description ||
                !listEquals(taskSteps(source).map((step) => step.id).toList(),
                    existing.map((step) => step.id).toList()))) {
          throw const MagicApplyConflict();
        }
        if (breakdownTarget != null &&
            !existing.any((step) =>
                step.id == breakdownTarget.id &&
                step.name == breakdownTarget.name &&
                step.description == breakdownTarget.description &&
                !step.isCompleted &&
                !step.isCancelled)) {
          throw const MagicApplyConflict();
        }
        if (change.estimate != null &&
            !mapEquals(current.magicEstimate?.toMap(),
                source.magicEstimate?.toMap()) &&
            !mapEquals(
                current.magicEstimate?.toMap(), change.estimate!.toMap())) {
          throw const MagicApplyConflict();
        }
        final steps = [...existing, ...added];
        var description = current.description;
        if (change.note case final note?) {
          final marker = description.indexOf(taskPhaseMarker);
          final body =
              marker == -1 ? description : description.substring(0, marker);
          if (body.trim() != note && !body.trimRight().endsWith('\n\n$note')) {
            description = change.withNote(body);
            if (marker != -1) {
              description += '\n\n${current.description.substring(marker)}';
            }
          }
        }
        return current.copyWith(
          task: change.title,
          description: description,
          magicEstimate: change.estimate,
          steps: change.steps.isEmpty ? null : steps,
          estimatedMinutes: change.steps.isEmpty
              ? null
              : taskLeafSteps(steps)
                  .fold<int>(0, (sum, step) => sum + step.minutes),
        );
      }),
    );
    if (result == null) return;
    if (openChecklistAfter && result.steps.isNotEmpty && navigator.mounted) {
      await _openChecklist(navigator, source);
      return;
    }
    if (messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Magic Todo applied to task.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    if (widget.checklistLabel case final label?) {
      return TextButton.icon(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 6),
        ),
        onPressed: widget.enabled
            ? () => _open(() => _openChecklist(
                Navigator.of(context, rootNavigator: true), task))
            : null,
        icon: const Icon(Icons.checklist, size: 18),
        label: Text(label),
      );
    }
    return IconButton(
      tooltip: 'Magic Todo for ${task.task}',
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      onPressed: widget.enabled
          ? () => _open(() => _suggest(context, task, openChecklistAfter: true))
          : null,
      icon: const Icon(Icons.auto_awesome_outlined),
    );
  }
}
