import 'package:material_ui/material_ui.dart';

import '../models/task_model.dart';
import '../services/hive_service.dart';
import '../widgets/quick_add_task_dialog.dart';
import '../widgets/routine_occurrence_dialog.dart';
import 'journal_view.dart';

Future<void> showCalendarTaskEditor(
  BuildContext context, {
  required HiveService hiveService,
  required Task task,
  DateTime? initialDate,
}) async {
  final isRoutine = isRoutineTask(task);
  if (isRoutine || hasTaskLinkedInstructions(hiveService, task)) {
    final action = await showRoutineOccurrenceDialog(
      context: context,
      task: task,
      hiveService: hiveService,
    );
    if (!context.mounted) return;

    switch (action) {
      case null:
      case RoutineOccurrenceAction.close:
        return;
      case RoutineOccurrenceAction.openJournal:
        Navigator.of(context).push(JournalView.route(
          hiveService: hiveService,
          initialDate: task.dueDate,
        ));
        return;
      case RoutineOccurrenceAction.disableRoutine:
        await hiveService.setRecurringTaskEnabledByReference(task, false);
        return;
      case RoutineOccurrenceAction.editDetails:
        await showTaskFormDialog(
          context,
          date: task.dueDate,
          initialTask: task,
          title: isRoutine ? 'Edit Routine Details' : 'View Task Details',
          actionLabel: isRoutine ? 'Save Routine' : 'Save Task',
          onSave: (edited) => hiveService.saveTaskChanges(task, edited),
        );
        return;
      case RoutineOccurrenceAction.missOccurrence:
        await hiveService.updateTaskByReference(
          task,
          task.copyWith(done: false, status: 'Missed'),
        );
        return;
      case RoutineOccurrenceAction.completeOccurrence:
        await hiveService.updateTaskByReference(
          task,
          task.copyWith(done: true, status: 'Completed'),
        );
        return;
    }
  }

  await showTaskFormDialog(
    context,
    date: initialDate ?? task.dueDate,
    initialTask: task,
    title: 'Update Task',
    actionLabel: 'Save Task',
    onSave: (updated) => hiveService.saveTaskChanges(task, updated),
    onRestore: () => hiveService.addTask(task.dueDate, task),
    onDelete: () => hiveService.deleteTaskByReference(task),
  );
}
