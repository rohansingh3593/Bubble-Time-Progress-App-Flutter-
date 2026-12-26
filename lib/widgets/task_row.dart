import 'package:material_ui/material_ui.dart';
import '../models/task_model.dart';
import '../models/task_step.dart';
import '../services/hive_service.dart';
import '../utils/task_time_utils.dart';
import 'magic_todo_task_action.dart';
import 'routine_occurrence_dialog.dart';
import 'task_completion.dart';

class TaskRow extends StatefulWidget {
  const TaskRow(
      {super.key,
      required this.task,
      required this.date,
      required this.service,
      this.onEdit,
      this.details,
      this.onDelete,
      this.compact = false,
      this.emphasizeSchedule = false});
  final Task task;
  final DateTime date;
  final HiveService service;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final String? details;
  final bool compact;
  final bool emphasizeSchedule;
  @override
  State<TaskRow> createState() => _TaskRowState();
}

class _TaskRowState extends State<TaskRow> {
  bool _busy = false;

  Future<void> _moveTo(DateTime date) async {
    final original = widget.task;
    final moved = original.copyWith(
        dueDate: DateTime(date.year, date.month, date.day,
            original.dueDate.hour, original.dueDate.minute));
    setState(() => _busy = true);
    try {
      await widget.service.saveTaskChanges(original, moved);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'Task moved to ${MaterialLocalizations.of(context).formatMediumDate(date)}')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not move this task. Please retry.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final complete = taskCompleted(task);
    final today = DateUtils.dateOnly(DateTime.now());
    final date = DateUtils.dateOnly(widget.date);
    final future = date.isAfter(today);
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    final cancelled = task.status == 'Cancelled';
    final canMove = !task.repeatTask && !complete && !cancelled;
    final minutes = widget.service.getTaskScheduledStartMinutes(task);
    final time = minutes == null
        ? null
        : TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60);
    final overdue = !complete && !cancelled && date.isBefore(today);
    final theme = Theme.of(context);
    final showMagicTodo = !isDailyJournalSystemTask(task);
    final steps = task.repeatTask ? const <TaskStep>[] : taskSteps(task);
    final hasChecklist = showMagicTodo && steps.isNotEmpty;
    final activeSteps = taskLeafSteps(steps).where((step) => !step.isCancelled);
    final stepCount = activeSteps.length;
    final checked = activeSteps.where((step) => step.isCompleted).length;
    final overdueColor = theme.colorScheme.error;
    final priority = task.priority.trim();
    final category = task.category.trim();
    final notes = widget.compact || !showMagicTodo
        ? ''
        : stripTaskSchedule(taskDescriptionForEditing(task));
    final metadata = [
      if (overdue) 'Overdue',
      if (cancelled) 'Cancelled',
      if (!widget.compact || date != today)
        MaterialLocalizations.of(context).formatMediumDate(date),
      if (time != null && !widget.emphasizeSchedule) time.format(context),
      if (priority.isNotEmpty && priority.toLowerCase() != 'medium')
        '$priority priority',
      if (task.urgent && priority.toLowerCase() != 'urgent') 'Urgent',
      if (task.important) 'Important',
      if (category.isNotEmpty &&
          (!widget.compact || category.toLowerCase() != 'personal'))
        category,
      if (task.estimatedMinutes > 0) '${task.estimatedMinutes} min',
      if (task.repeatTask) task.repeatFrequency ?? 'Daily'
    ].join(' \u2022 ');
    final metadataStyle = theme.textTheme.bodySmall?.copyWith(
        color: overdue ? overdueColor : theme.colorScheme.onSurfaceVariant);
    return Card(
        margin: widget.compact
            ? const EdgeInsets.symmetric(horizontal: 4, vertical: 2)
            : null,
        color: overdue
            ? Color.alphaBlend(
                overdueColor.withValues(alpha: 0.10), theme.colorScheme.surface)
            : null,
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Tooltip(
              message: future
                  ? 'Available on the task date'
                  : complete
                      ? 'Reopen task'
                      : 'Complete task',
              child: Checkbox(
                  value: complete,
                  semanticLabel:
                      '${complete ? 'Reopen' : 'Complete'} ${task.task}',
                  onChanged: _busy ||
                          future ||
                          (task.repeatTask && !task.routineEnabled) ||
                          cancelled
                      ? null
                      : (value) async {
                          setState(() => _busy = true);
                          await changeTaskCompletion(context, widget.service,
                              task, widget.date, value == true);
                          if (mounted) setState(() => _busy = false);
                        })),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                InkWell(
                    onTap: _busy ? null : widget.onEdit,
                    child: Padding(
                        padding: EdgeInsets.symmetric(
                            vertical: widget.compact ? 8 : 12),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(task.task,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      decoration: complete
                                          ? TextDecoration.lineThrough
                                          : null)),
                              if (widget.emphasizeSchedule && time != null) ...[
                                const SizedBox(height: 2),
                                Wrap(
                                  spacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Icon(Icons.schedule,
                                        size: 16,
                                        color:
                                            theme.colorScheme.onSurfaceVariant),
                                    Text(time.format(context),
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                                color:
                                                    theme.colorScheme.onSurface,
                                                fontWeight: FontWeight.w500)),
                                  ],
                                ),
                              ],
                              if (metadata.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(metadata, style: metadataStyle),
                              ],
                              if (notes.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(notes,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall),
                              ],
                              if (widget.details != null)
                                Text(widget.details!,
                                    style: theme.textTheme.bodySmall),
                            ]))),
                if (hasChecklist)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: MagicTodoTaskAction(
                      task: task,
                      storage: widget.service,
                      enabled: !_busy,
                      checklistLabel: stepCount == 0
                          ? 'Open checklist'
                          : '$checked of $stepCount ${stepCount == 1 ? 'subtask' : 'subtasks'}',
                    ),
                  ),
              ])),
          if (_busy)
            const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, semanticsLabel: 'Saving task'))),
          if (showMagicTodo && !hasChecklist)
            MagicTodoTaskAction(
                task: task, storage: widget.service, enabled: !_busy),
          if (widget.onEdit != null || widget.onDelete != null || canMove)
            PopupMenuButton<String>(
              enabled: !_busy,
              tooltip: 'Actions for ${task.task}',
              onSelected: (value) {
                if (value == 'edit') {
                  widget.onEdit?.call();
                } else if (value == 'today') {
                  _moveTo(today);
                } else if (value == 'tomorrow') {
                  _moveTo(tomorrow);
                } else {
                  widget.onDelete?.call();
                }
              },
              itemBuilder: (_) => [
                if (widget.onEdit != null)
                  const PopupMenuItem(
                      value: 'edit', child: Text('Edit details')),
                if (canMove && !DateUtils.isSameDay(widget.date, today))
                  const PopupMenuItem(
                      value: 'today', child: Text('Move to today')),
                if (canMove && !DateUtils.isSameDay(widget.date, tomorrow))
                  const PopupMenuItem(
                      value: 'tomorrow', child: Text('Move to tomorrow')),
                if (widget.onDelete != null)
                  PopupMenuItem(
                      value: 'delete',
                      child: Text('Delete',
                          style: TextStyle(color: overdueColor))),
              ],
            ),
        ]));
  }
}
