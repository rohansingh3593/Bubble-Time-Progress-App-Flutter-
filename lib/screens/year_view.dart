import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import '../widgets/period_progress_bubble_map.dart';
import '../widgets/quick_add_task_dialog.dart';
import '../widgets/routine_occurrence_dialog.dart';
import '../widgets/productivity_period_summary.dart';
import '../services/hive_service.dart';
import '../constants/dashboard_themes.dart';
import '../models/task_model.dart';
import '../models/productivity_snapshot.dart';
import 'journal_view.dart';
import 'day_view.dart';
import '../utils/text_formatters.dart';

class YearView extends StatefulWidget {
  final HiveService hiveService;
  final DateTime? initialDate;
  final ValueChanged<DateTime>? onDateChanged;
  final ValueChanged<DateTime>? onOpenDate;
  final bool showPeriodControls;

  const YearView(
      {super.key,
      required this.hiveService,
      this.initialDate,
      this.onDateChanged,
      this.onOpenDate,
      this.showPeriodControls = true});

  @override
  State<YearView> createState() => _YearViewState();
}

class _YearViewState extends State<YearView> {
  late DateTime _currentYear;
  final ScrollController _yearSelectorController = ScrollController();
  int? _highlightedProgressMonth;
  final Set<int> _expandedAgendaMonths = {};

  @override
  void didUpdateWidget(covariant YearView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialDate != null &&
        widget.initialDate != oldWidget.initialDate) {
      _currentYear = widget.initialDate!;
      _centerSelectedYearAfterLayout();
    }
  }

  @override
  void initState() {
    super.initState();
    _currentYear = widget.initialDate ?? DateTime.now();
    _centerSelectedYearAfterLayout();
  }

  @override
  void dispose() {
    _yearSelectorController.dispose();
    super.dispose();
  }

  List<int> _selectorYears() {
    final selectedYear = _currentYear.year;
    return List.generate(9, (index) => selectedYear - 4 + index);
  }

  void _centerSelectedYearAfterLayout() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_yearSelectorController.hasClients) return;
      final selectedIndex = _selectorYears().indexOf(_currentYear.year);
      final target =
          (selectedIndex * 96.0) - (MediaQuery.of(context).size.width / 2) + 72;
      _yearSelectorController.animateTo(
        target.clamp(0.0, _yearSelectorController.position.maxScrollExtent),
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Widget _yearAgendaMonthTile(int month, String monthLabel) {
    final expanded = _expandedAgendaMonths.contains(month);
    return ExpansionTile(
      title: Text(monthLabel),
      onExpansionChanged: (value) => setState(() {
        if (value) {
          _expandedAgendaMonths.add(month);
        } else {
          _expandedAgendaMonths.remove(month);
        }
      }),
      children: expanded
          ? [
              for (var dayNumber = 1;
                  dayNumber <= DateTime(_currentYear.year, month + 1, 0).day;
                  dayNumber++)
                _yearAgendaDayTile(
                  DateTime(_currentYear.year, month, dayNumber),
                  monthLabel,
                ),
            ]
          : const [],
    );
  }

  Widget _yearAgendaDayTile(DateTime date, String monthLabel) {
    final tasks = widget.hiveService
        .getMasterTaskOccurrencesForDate(date)
        .where((task) => DateUtils.isSameDay(task.dueDate, date))
        .toList();
    final taskSummary = tasks.isEmpty
        ? 'No tasks planned'
        : tasks.take(2).map((task) => toTitleCase(task.task)).join(' • ') +
            (tasks.length > 2 ? ' • +${tasks.length - 2} more' : '');

    return ListTile(
      dense: true,
      title: Text('${date.day} $monthLabel'),
      subtitle: Text(taskSummary, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: tasks.isEmpty
          ? null
          : CircleAvatar(
              radius: 14,
              backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
              foregroundColor:
                  Theme.of(context).colorScheme.onSecondaryContainer,
              child:
                  Text('${tasks.length}', style: const TextStyle(fontSize: 12)),
            ),
      onTap: () {
        if (widget.onOpenDate != null) {
          widget.onOpenDate!(date);
          return;
        }
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => DayView(
              hiveService: widget.hiveService,
              initialDate: date,
            ),
          ),
        );
      },
    );
  }

  void _selectYear(int year) {
    setState(() {
      _currentYear = DateTime(year);
    });
    widget.onDateChanged?.call(_currentYear);
    _centerSelectedYearAfterLayout();
  }

  void _openJournalForTask(Task task) {
    Navigator.of(context).push(
      JournalView.route(
          hiveService: widget.hiveService, initialDate: task.dueDate),
    );
  }

  Future<void> _editTask(Task task) async {
    if (isRoutineTask(task) ||
        hasTaskLinkedInstructions(widget.hiveService, task)) {
      final action = await showRoutineOccurrenceDialog(
          context: context, task: task, hiveService: widget.hiveService);
      if (action == null || action == RoutineOccurrenceAction.close) return;

      switch (action) {
        case RoutineOccurrenceAction.openJournal:
          _openJournalForTask(task);
          return;
        case RoutineOccurrenceAction.disableRoutine:
          await widget.hiveService
              .setRecurringTaskEnabledByReference(task, false);
          return;
        case RoutineOccurrenceAction.editDetails:
          await showTaskFormDialog(
            context,
            date: task.dueDate,
            initialTask: task,
            title: isRoutineTask(task)
                ? 'Edit Routine Details'
                : 'View Task Details',
            actionLabel: isRoutineTask(task) ? 'Save Routine' : 'Save Task',
            onSave: (edited) =>
                widget.hiveService.saveTaskChanges(task, edited),
          );
          return;
        case RoutineOccurrenceAction.missOccurrence:
          await widget.hiveService.updateTaskByReference(
              task, task.copyWith(done: false, status: 'Missed'));
          return;
        case RoutineOccurrenceAction.completeOccurrence:
          await widget.hiveService.updateTaskByReference(
              task, task.copyWith(done: true, status: 'Completed'));
          return;
        case RoutineOccurrenceAction.close:
          return;
      }
    }

    await showTaskFormDialog(
      context,
      date: task.dueDate,
      initialTask: task,
      title: 'Update Task',
      actionLabel: 'Save Task',
      onSave: (updated) => widget.hiveService.saveTaskChanges(task, updated),
      onRestore: () => widget.hiveService.addTask(task.dueDate, task),
      onDelete: () => widget.hiveService.deleteTaskByReference(task),
    );
  }

  bool _isCompletedTask(Task task) {
    return task.done || task.status.trim().toLowerCase() == 'completed';
  }

  List<DateTime> _daysInCurrentYear() {
    final daysInYear = DateTime(_currentYear.year + 1, 1, 1)
        .difference(DateTime(_currentYear.year, 1, 1))
        .inDays;
    return List.generate(
        daysInYear, (index) => DateTime(_currentYear.year, 1, index + 1));
  }

  PeriodProductivityStats _yearlyProductivityStats() {
    final days = _daysInCurrentYear();
    final snapshots = days
        .map((date) =>
            widget.hiveService.calculateProductivitySnapshotForDate(date))
        .toList();
    final yearTasks = days
        .expand((date) => widget.hiveService.getTasksForDate(date))
        .toList();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final completedTasks = yearTasks.where(_isCompletedTask).length;
    final pendingTasks = yearTasks
        .where((task) => !_isCompletedTask(task) && task.status != 'Cancelled')
        .length;
    final overdueTasks = yearTasks.where((task) {
      final due =
          DateTime(task.dueDate.year, task.dueDate.month, task.dueDate.day);
      return due.isBefore(today) &&
          !_isCompletedTask(task) &&
          task.status != 'Cancelled';
    }).length;

    return PeriodProductivityStats(
      title: '📆 Year Productivity',
      periodLabel: '${_currentYear.year}',
      snapshots: snapshots,
      maximumPoints: days.length * ProductivitySnapshot.maximumPoints.round(),
      totalDays: days.length,
      completedTasks: completedTasks,
      pendingTasks: pendingTasks,
      overdueTasks: overdueTasks,
      intervals: _yearlyMonthIntervals(snapshots),
    );
  }

  List<ProductivityIntervalSummary> _yearlyMonthIntervals(
      List<ProductivitySnapshot> snapshots) {
    const labels = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    return List.generate(12, (monthIndex) {
      final month = monthIndex + 1;
      final monthSnapshots =
          snapshots.where((snapshot) => snapshot.date.month == month).toList();
      final points = monthSnapshots.fold<int>(
          0, (sum, snapshot) => sum + snapshot.totalPoints);
      final maxPoints =
          monthSnapshots.length * ProductivitySnapshot.maximumPoints;
      return ProductivityIntervalSummary(
        label: labels[monthIndex],
        points: points,
        score: maxPoints == 0
            ? 0
            : (points / maxPoints * 100).clamp(0.0, 100.0).toDouble(),
      );
    });
  }

  List<Task> _getYearlyRepeatingTasks() {
    final allTasksByDate = widget.hiveService.getAllTasksByDate();
    final yearStart = DateTime(_currentYear.year, 1, 1);
    final yearEnd = DateTime(_currentYear.year, 12, 31);

    return allTasksByDate.values.expand((tasks) => tasks).where((task) {
      final dueDate =
          DateTime(task.dueDate.year, task.dueDate.month, task.dueDate.day);
      return task.repeatTask &&
          task.repeatFrequency == 'Yearly' &&
          !dueDate.isBefore(yearStart) &&
          !dueDate.isAfter(yearEnd);
    }).toList();
  }

  Widget _yearlyTasksPanel(List<Task> tasks) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: const PageStorageKey('yearly-routines'),
        initiallyExpanded: true,
        title: Text('Yearly routines'),
        shape: const Border(),
        childrenPadding: const EdgeInsets.only(bottom: 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (tasks.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'No yearly routines for this period',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            )
          else
            for (final task in tasks)
              ListTile(
                dense: true,
                onTap: () => _editTask(task),
                title: Text(toTitleCase(task.task)),
                subtitle: Text('${task.priority} ? ${task.status}'),
              ),
        ],
      ),
    );
  }

  Widget _yearBubbleSelector() {
    final years = _selectorYears();
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: colorScheme.outlineVariant),
        boxShadow: [
          BoxShadow(
              color: colorScheme.shadow.withValues(alpha: 0.08),
              blurRadius: 12,
              offset: const Offset(0, 7))
        ],
      ),
      child: SingleChildScrollView(
        controller: _yearSelectorController,
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          children: years.map((year) {
            final selected = year == _currentYear.year;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5),
              child: _PeriodSelectorPill(
                label: '$year',
                selected: selected,
                onTap: () => _selectYear(year),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  DashboardThemeStyle _selectedDashboardTheme() {
    return DashboardThemeStyle.of(
      widget.hiveService.getDashboardTheme(),
      palette: widget.hiveService.getDashboardPalette(),
    );
  }

  Widget _yearDayProgressMap(DashboardThemeStyle selectedDashboardTheme) {
    final theme = selectedDashboardTheme;
    final yearStart = DateTime(_currentYear.year, 1, 1);
    final totalDays =
        DateTime(_currentYear.year + 1, 1, 1).difference(yearStart).inDays;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final isCurrentYear = _currentYear.year == today.year;
    final todayDayOfYear =
        isCurrentYear ? today.difference(yearStart).inDays + 1 : -1;
    final selectedYearIsPast = _currentYear.year < today.year;
    final selectedYearIsFuture = _currentYear.year > today.year;
    final currentMonth = isCurrentYear ? today.month : null;
    final passedDays = selectedYearIsPast
        ? totalDays
        : selectedYearIsFuture
            ? 0
            : (todayDayOfYear - 1).clamp(0, totalDays).toInt();
    final remainingDays = selectedYearIsPast
        ? 0
        : selectedYearIsFuture
            ? totalDays
            : (totalDays - todayDayOfYear).clamp(0, totalDays).toInt();
    final progress =
        totalDays == 0 ? 0.0 : (passedDays / totalDays).clamp(0.0, 1.0);
    final progressLabel = '${(progress * 100).round()}%';
    const monthLabels = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];

    int monthStartDay(int month) =>
        DateTime(_currentYear.year, month, 1).difference(yearStart).inDays + 1;
    int monthEndDay(int month) =>
        DateTime(_currentYear.year, month + 1, 1).difference(yearStart).inDays;

    bool isHighlightedMonthDay(int dayOfYear) {
      final highlighted = _highlightedProgressMonth;
      if (highlighted == null) return false;
      return dayOfYear >= monthStartDay(highlighted) &&
          dayOfYear <= monthEndDay(highlighted);
    }

    void showCurrentMonthSummary() {
      final month = currentMonth;
      if (month == null) return;
      final daysInMonth = DateTime(today.year, month + 1, 0).day;
      final monthPassed = (today.day - 1).clamp(0, daysInMonth).toInt();
      final monthRemaining =
          (daysInMonth - today.day).clamp(0, daysInMonth).toInt();
      final monthProgress =
          daysInMonth == 0 ? 0 : ((monthPassed / daysInMonth) * 100).round();
      setState(() => _highlightedProgressMonth = month);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                '$monthPassed Days Passed • $monthRemaining Days Remaining • $monthProgress% Complete')),
      );
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (!mounted || _highlightedProgressMonth != month) return;
        setState(() => _highlightedProgressMonth = null);
      });
    }

    final material = Theme.of(context);
    final scheme = material.colorScheme;
    final text = material.textTheme;
    final passedColor = Color.alphaBlend(
      theme.primary.withValues(alpha: 0.30),
      scheme.surface,
    );
    final remainingColor = Color.alphaBlend(
      scheme.onSurface.withValues(alpha: 0.08),
      scheme.surface,
    );
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            'Year progress',
            style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          progressLabel,
          style: text.headlineMedium?.copyWith(
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '$passedDays days passed • $remainingDays days left',
          style: text.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 8),
        LinearProgressIndicator(
          value: progress,
          minHeight: 4,
          borderRadius: BorderRadius.circular(4),
          color: theme.primary,
          backgroundColor: remainingColor,
        ),
      ],
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 800;
          final chartWidth =
              wide ? constraints.maxWidth * 0.64 : constraints.maxWidth;
          final columns = chartWidth < 440 ? 16 : (chartWidth < 640 ? 24 : 28);
          const spacing = 4.0;
          final bubbleSize = ((chartWidth - spacing * (columns - 1)) / columns)
              .clamp(0.0, 20.0)
              .floorToDouble();
          final gridWidth = bubbleSize * columns + spacing * (columns - 1);
          final duration = MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160);
          final chart = SizedBox(
            width: gridWidth,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: List.generate(monthLabels.length, (index) {
                    final label = monthLabels[index];
                    final isRunningMonth = currentMonth == index + 1;
                    return Expanded(
                      child: Tooltip(
                        message: label,
                        child: Material(
                          color:
                              isRunningMonth ? passedColor : Colors.transparent,
                          borderRadius: BorderRadius.circular(8),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap:
                                isRunningMonth ? showCurrentMonthSummary : null,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: 8, horizontal: 2),
                              child: Text(
                                gridWidth < 480 ? label[0] : label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: text.bodySmall?.copyWith(
                                  color: isRunningMonth
                                      ? scheme.onSurface
                                      : scheme.onSurfaceVariant,
                                  fontWeight: isRunningMonth
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: spacing,
                  runSpacing: spacing,
                  children: List.generate(totalDays, (index) {
                    final dayOfYear = index + 1;
                    final date = yearStart.add(Duration(days: index));
                    final isToday =
                        isCurrentYear && dayOfYear == todayDayOfYear;
                    final isHighlighted = isHighlightedMonthDay(dayOfYear);
                    final fill = isToday
                        ? scheme.surface
                        : isHighlighted
                            ? theme.primary.withValues(alpha: 0.50)
                            : dayOfYear <= passedDays
                                ? passedColor
                                : remainingColor;
                    return Tooltip(
                      message:
                          '${date.day}/${date.month}/${date.year} • Day $dayOfYear',
                      child: AnimatedContainer(
                        duration: duration,
                        curve: Curves.easeOut,
                        width: bubbleSize,
                        height: bubbleSize,
                        decoration: BoxDecoration(
                          color: fill,
                          shape: BoxShape.circle,
                          border: isToday
                              ? Border.all(color: theme.primary, width: 2)
                              : null,
                        ),
                      ),
                    );
                  }),
                ),
                const SizedBox(height: 12),
                ProgressBubbleLegend(
                  passedColor: passedColor,
                  currentOutline: theme.primary,
                  remainingColor: remainingColor,
                ),
              ],
            ),
          );

          if (wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: summary),
                const SizedBox(width: 32),
                chart
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [summary, const SizedBox(height: 16), chart],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final isCurrentYear = _currentYear.year == now.year;
    final todayStart = DateTime(now.year, now.month, now.day);

    return Scaffold(
      appBar: widget.showPeriodControls
          ? AppBar(
              title: Text('${_currentYear.year}'),
              automaticallyImplyLeading: false,
            )
          : null,
      body: ValueListenableBuilder(
        valueListenable: widget.hiveService.getBoxListenable(),
        builder: (context, box, _) {
          final yearlyTasks = _getYearlyRepeatingTasks();
          final yearlyStats = _yearlyProductivityStats();
          final selectedDashboardTheme = _selectedDashboardTheme();
          return ListView(
            padding: const EdgeInsets.all(16.0),
            children: [
              if (widget.showPeriodControls) ...[
                _yearBubbleSelector(),
                const SizedBox(height: 16),
              ],
              if (isCurrentYear)
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: () async {
                      await showQuickAddTaskDialog(
                        context,
                        todayStart,
                        widget.hiveService,
                      );
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('Add task'),
                  ),
                ),
              if (isCurrentYear) const SizedBox(height: 12),
              _yearAgenda(month: _yearMonthLabels),
              const SizedBox(height: 8),
              _yearlyTasksPanel(yearlyTasks),
              const SizedBox(height: 16),
              _yearDayProgressMap(selectedDashboardTheme),
              const SizedBox(height: 16),
              ExpansionTile(title: const Text('Year summary'), children: [
                ProductivityPeriodSummaryCard(stats: yearlyStats)
              ]),
            ],
          );
        },
      ),
    );
  }

  static const List<String> _yearMonthLabels = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec'
  ];

  Widget _yearAgenda({required List<String> month}) {
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.surface,
      child: ExpansionTile(
        leading:
            Icon(Icons.view_agenda_outlined, color: theme.colorScheme.primary),
        title: const Text('Browse dates and tasks'),
        subtitle: const Text('Open a date from the year agenda'),
        children: [
          for (var monthNumber = 1; monthNumber <= 12; monthNumber++)
            _yearAgendaMonthTile(monthNumber, month[monthNumber - 1]),
        ],
      ),
    );
  }
}

class _PeriodSelectorPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _PeriodSelectorPill(
      {required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return AnimatedScale(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutBack,
      scale: selected ? 1.08 : 1.0,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            constraints: const BoxConstraints(minWidth: 80, minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              color: selected ? colorScheme.primary : colorScheme.surface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                  color: selected
                      ? colorScheme.primary
                      : colorScheme.outlineVariant,
                  width: selected ? 1.8 : 1),
              boxShadow: selected
                  ? [
                      BoxShadow(
                          color: colorScheme.primary.withValues(alpha: 0.24),
                          blurRadius: 16,
                          offset: const Offset(0, 7))
                    ]
                  : [
                      BoxShadow(
                          color: colorScheme.shadow.withValues(alpha: 0.04),
                          blurRadius: 8,
                          offset: const Offset(0, 4))
                    ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: selected
                        ? colorScheme.onPrimary
                        : colorScheme.onSurface,
                    fontWeight: selected ? FontWeight.w900 : FontWeight.w800,
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 7),
                  Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                          color: colorScheme.onPrimary,
                          shape: BoxShape.circle)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
