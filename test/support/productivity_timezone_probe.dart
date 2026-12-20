import 'package:momentum/models/productivity_snapshot.dart';
import 'package:momentum/models/rank_profile.dart';
import 'package:momentum/models/task_model.dart';

// Compile with dart compile js and run in Node with TZ set to each zone.
void main() {
  final cases = [
    [DateTime(2024, 3, 30), DateTime(2024, 3, 31), DateTime(2024, 4, 1)],
    [DateTime(2024, 10, 26), DateTime(2024, 10, 27), DateTime(2024, 10, 28)],
  ];
  final failures = <String>[];
  for (final days in cases) {
    final stats = LifetimeProductivityStats.fromSnapshots([
      for (final day in days)
        ProductivitySnapshot(
          date: day,
          bothHours: 0,
          importantHours: 0,
          urgentHours: 0,
          neitherHours: 1,
          totalHours: 1,
          totalPoints: 60,
          basePoints: 60,
          streakBonusPoints: 0,
          productivityScore: 100,
          rating: 'Excellent',
          completedTasks: 1,
          routineCompletions: 0,
          projectPhasesCompleted: 0,
          completedTaskNames: const ['Finish review'],
          pointEvents: const [],
        ),
    ], now: days.last);
    final profile = RankProfile.calculate(
      username: 'Test profile',
      allTasksByDate: {
        for (final day in days)
          day: [
            Task(
              id: 'task-${day.month}-${day.day}',
              task: 'Finish review',
              dueDate: day,
              status: 'Completed',
              done: true,
            ),
          ],
      },
      lifetimeStats: stats,
      now: days.last,
    );

    final actual = (
      stats.currentStreak,
      stats.bestStreak,
      profile.activeStreak,
      profile.longestStreak,
      profile.xp,
    );
    // Three completions (30 points), three active days (12), three daily
    // goals (24), two three-day streak components (60), score 100, and XP 18.
    const expected = (3, 3, 3, 3, 244);
    final offsets = days.map((day) => day.timeZoneOffset).join(' / ');
    // ignore: avoid_print
    print(
        '${days.first.toIso8601String().split('T').first} ($offsets) $actual');
    if (actual != expected) failures.add('Expected $expected, got $actual');
  }
  if (failures.isNotEmpty) throw StateError(failures.join('\n'));
}
