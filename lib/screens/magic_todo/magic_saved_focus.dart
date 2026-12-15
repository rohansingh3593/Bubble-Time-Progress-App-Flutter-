import 'package:material_ui/material_ui.dart';

import '../../models/magic_focus_checkpoint.dart';
import '../../models/task_model.dart';
import '../../models/task_step.dart';
import '../../services/hive_service.dart';
import '../../utils/entity_id.dart';
import '../../utils/task_time_utils.dart';
import '../../widgets/task_completion.dart';
import 'magic_focus_screen.dart';

bool canFocusTask(HiveService storage, Task task) =>
    !task.repeatTask &&
    !storage.isDailyJournalTask(task) &&
    !taskCompleted(task) &&
    task.status.trim().toLowerCase() != 'cancelled' &&
    !DateUtils.dateOnly(task.dueDate)
        .isAfter(DateUtils.dateOnly(DateTime.now()));

Future<void> openSavedMagicFocus(
    BuildContext context, HiveService storage, Task source) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.of(context);
  var task = storage.findStoredTask(source.id);
  if (task == null || !canFocusTask(storage, task)) return;
  final existing = storage.magicFocusCheckpoint;
  if (existing != null && existing.taskId != task.id) {
    final prior = storage.findStoredTask(existing.taskId);
    if (prior != null && canFocusTask(storage, prior)) {
      final resume = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('A focus session is saved'),
          content: Text(
              'Resume ${prior.task} or start a session for ${source.task}?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Resume saved session'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Replace session'),
            ),
          ],
        ),
      );
      if (resume == null || !navigator.mounted) return;
      if (resume) task = prior;
    }
  }
  final selected = storage.findStoredTask(task.id);
  if (selected == null || !canFocusTask(storage, selected)) return;
  final all = taskSteps(selected);
  final active = taskLeafSteps(taskStepTree(all).map((node) => node.step))
      .where((step) => !step.isCompleted && !step.isCancelled)
      .toList();
  if (all.isEmpty) {
    active.add(TaskStep(
      id: selected.id,
      name: selected.task,
      minutes: selected.magicEstimate?.likely ?? taskPlannedMinutes(selected),
    ));
  }
  final checkpoint = existing?.taskId == selected.id ? existing : null;
  active
      .removeWhere((step) => checkpoint?.skippedIds.contains(step.id) == true);
  if (active.isEmpty) {
    if (checkpoint != null) {
      try {
        await storage.saveMagicFocus(null,
            expectedSessionId: checkpoint.sessionId);
      } catch (_) {
        if (messenger.mounted) {
          messenger.showSnackBar(const SnackBar(
              content: Text('Could not close the saved session.')));
        }
      }
    }
    return;
  }
  final restored = active.indexWhere((step) => step.id == checkpoint?.itemId);
  if (restored > 0) active.insert(0, active.removeAt(restored));
  final sessionId = checkpoint?.sessionId ?? newEntityId();
  var expected = existing?.sessionId;
  Future<void> save(String? itemId, int elapsed, List<String> skipped) async {
    await storage.saveMagicFocus(
      itemId == null
          ? null
          : MagicFocusCheckpoint(
              sessionId: sessionId,
              taskId: selected.id,
              itemId: itemId,
              elapsedSeconds: elapsed,
              skippedIds: skipped,
            ),
      expectedSessionId: expected,
    );
    expected = itemId == null ? null : sessionId;
  }

  try {
    await save(active.first.id, restored < 0 ? 0 : checkpoint!.elapsedSeconds,
        checkpoint?.skippedIds ?? const []);
  } catch (_) {
    if (messenger.mounted) {
      messenger.showSnackBar(const SnackBar(
          content: Text('Could not open the focus session. Try again.')));
    }
    return;
  }
  if (!navigator.mounted) return;
  await navigator.push<void>(MaterialPageRoute(
    builder: (routeContext) => MagicFocusScreen(
      title: selected.task,
      steps: active,
      isPreview: false,
      restoredSeconds: restored < 0 ? 0 : checkpoint!.elapsedSeconds,
      initiallySkipped: checkpoint?.skippedIds ?? const [],
      onCheckpoint: save,
      onFinishTask: all.isEmpty
          ? null
          : () async {
              final current = storage.findStoredTask(selected.id);
              if (current == null ||
                  !canFocusTask(storage, current) ||
                  taskLeafSteps(taskSteps(current))
                      .any((step) => !step.isCompleted && !step.isCancelled)) {
                throw StateError('The task still has unfinished work.');
              }
              return changeTaskCompletion(
                  routeContext, storage, current, current.dueDate, true);
            },
      onFinishStep: (step, minutes) async {
        final current = storage.findStoredTask(selected.id);
        if (current == null) throw StateError('The task was removed.');
        if (all.isNotEmpty) {
          await storage.setTaskStepCompleted(current, step.id, true,
              actualMinutes: minutes);
          return;
        }
        if (taskCompleted(current)) return;
        if (!canFocusTask(storage, current) || taskSteps(current).isNotEmpty) {
          throw StateError('The task changed during focus.');
        }
        if (!await changeTaskCompletion(
            routeContext, storage, current, current.dueDate, true)) {
          throw StateError(
              'Task completion was cancelled or could not be saved.');
        }
      },
    ),
  ));
}
