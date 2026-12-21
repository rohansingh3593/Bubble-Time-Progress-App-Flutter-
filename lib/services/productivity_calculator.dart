import '../models/instruction.dart';
import '../models/productivity_snapshot.dart';
import '../models/task_model.dart';
import '../models/task_step.dart';
import '../utils/task_time_utils.dart';
import 'routine_schedule.dart';

/// Scores the day's records. The caller owns occurrence selection and storage.
ProductivitySnapshot calculateDailyProductivity(
  DateTime day, {
  required Iterable<Task> tasks,
  required bool Function(Task) isDailyJournalTask,
  required int Function(Task) routineStreakFor,
  required Iterable<(InstructionRule, InstructionHistoryEntry)>
      followedInstructions,
}) {
  final totals = _DailyProductivity();
  for (final task in tasks) {
    final phases =
        task.repeatTask ? const <TaskStep>[] : taskLeafSteps(taskSteps(task));
    if (phases.isNotEmpty) {
      totals.addProject(task, phases);
      continue;
    }
    final minutes = taskRecordedMinutesForDay(task);
    if (minutes <= 0) continue;
    totals.addTask(task, minutes, isDailyJournalTask, routineStreakFor);
  }
  for (final (instruction, entry) in followedInstructions) {
    totals.addInstruction(instruction, entry);
  }
  return totals.snapshot(day);
}

enum _Priority {
  both(100),
  important(80),
  urgent(50),
  neither(10);

  const _Priority(this.hourlyRate);
  final int hourlyRate;
}

class _DailyProductivity {
  final minutesByPriority = List<int>.filled(_Priority.values.length, 0);
  final completedTaskNames = <String>[];
  final pointEvents = <ProductivityPointEvent>[];
  var completedTasks = 0;
  var routineCompletions = 0;
  var projectPhasesCompleted = 0;
  var basePoints = 0;
  var streakBonusPoints = 0;
  var timingBonusPoints = 0;

  int _recordMinutes(int minutes,
      {required bool urgent, required bool important}) {
    final priority = switch ((urgent, important)) {
      (true, true) => _Priority.both,
      (false, true) => _Priority.important,
      (true, false) => _Priority.urgent,
      (false, false) => _Priority.neither,
    };
    minutesByPriority[priority.index] += minutes;
    return (minutes / 60 * priority.hourlyRate).round();
  }

  void addProject(Task task, List<TaskStep> phases) {
    final completed = phases.where((phase) => phase.isCompleted).toList();
    if (completed.isEmpty) return;

    var points = 0;
    var minutes = 0;
    for (final phase in completed) {
      minutes += phase.recordedMinutes;
      points += _recordMinutes(phase.recordedMinutes,
          urgent: phase.urgent, important: phase.important);
    }

    final count = completed.length;
    projectPhasesCompleted += count;
    if (isTaskCompletedForTimeTracking(task)) completedTasks++;
    completedTaskNames.add('${task.task} ($count/${phases.length} phases)');
    basePoints += points;
    pointEvents.add(ProductivityPointEvent(
      title: '${task.task} Phase Progress',
      basePoints: points,
      streakBonusPoints: 0,
      timingBonusPoints: 0,
      pointsBonus: 0,
      totalPoints: points,
      reason:
          '$count project phase${count == 1 ? '' : 's'} completed • $minutes min recorded',
    ));
  }

  void addTask(
    Task task,
    int minutes,
    bool Function(Task) isDailyJournalTask,
    int Function(Task) routineStreakFor,
  ) {
    final points =
        _recordMinutes(minutes, urgent: task.urgent, important: task.important);
    var streakBonus = 0;
    var timingBonus = const RoutineTimingBonus.none();
    var reason = 'Base productivity points';
    if (isTaskCompletedForTimeTracking(task)) {
      completedTasks++;
      completedTaskNames.add(task.task);
      if (task.repeatTask) {
        if (!isDailyJournalTask(task)) routineCompletions++;
        final streak = routineStreakFor(task);
        streakBonus = const {
              3: 10,
              7: 25,
              15: 50,
              30: 100,
              60: 200,
              100: 500
            }[streak] ??
            0;
        timingBonus = routineTimingBonusForTask(task);
        if (streakBonus > 0) reason = '$streak-day streak milestone';
        if (timingBonus.points > 0) {
          reason = streakBonus > 0
              ? '$reason • ${timingBonus.reason}'
              : timingBonus.reason;
        }
      }
    }

    basePoints += points;
    streakBonusPoints += streakBonus;
    timingBonusPoints += timingBonus.points;
    pointEvents.add(ProductivityPointEvent(
      title: '${task.task} Completed',
      basePoints: points,
      streakBonusPoints: streakBonus,
      timingBonusPoints: timingBonus.points,
      pointsBonus: timingBonus.xp,
      totalPoints: points + streakBonus + timingBonus.points,
      reason: reason,
    ));
  }

  void addInstruction(
      InstructionRule instruction, InstructionHistoryEntry entry) {
    timingBonusPoints += entry.bonusPoints;
    pointEvents.add(ProductivityPointEvent(
      title: '✅ Instruction followed: ${instruction.name}',
      basePoints: 0,
      streakBonusPoints: 0,
      timingBonusPoints: entry.bonusPoints,
      pointsBonus: entry.pointsEarned,
      totalPoints: entry.bonusPoints,
      reason: instruction.description.isEmpty
          ? 'Instruction bonus'
          : instruction.description,
    ));
  }

  ProductivitySnapshot snapshot(DateTime day) {
    final bothHours = minutesByPriority[_Priority.both.index] / 60.0;
    final importantHours = minutesByPriority[_Priority.important.index] / 60.0;
    final urgentHours = minutesByPriority[_Priority.urgent.index] / 60.0;
    final neitherHours = minutesByPriority[_Priority.neither.index] / 60.0;
    final totalPoints = basePoints + streakBonusPoints + timingBonusPoints;
    final score = (totalPoints / ProductivitySnapshot.maximumPoints * 100)
        .clamp(0.0, 100.0)
        .toDouble();
    return ProductivitySnapshot(
      date: day,
      bothHours: bothHours,
      importantHours: importantHours,
      urgentHours: urgentHours,
      neitherHours: neitherHours,
      totalHours: bothHours + importantHours + urgentHours + neitherHours,
      totalPoints: totalPoints,
      basePoints: basePoints,
      streakBonusPoints: streakBonusPoints,
      timingBonusPoints: timingBonusPoints,
      productivityScore: score,
      rating: ProductivitySnapshot.ratingForScore(score),
      completedTasks: completedTasks,
      routineCompletions: routineCompletions,
      projectPhasesCompleted: projectPhasesCompleted,
      completedTaskNames: completedTaskNames,
      pointEvents: pointEvents,
    );
  }
}
