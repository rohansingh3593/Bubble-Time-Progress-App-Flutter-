import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../services/cloud_sync_credentials.dart';
import '../services/hive_service.dart';
import '../services/local_web_controller.dart';
import '../services/offline_voice_service.dart';
import '../constants/dashboard_themes.dart';
import '../models/task_model.dart';
import '../utils/calendar_dates.dart';
import '../widgets/quick_add_task_dialog.dart';
import '../widgets/task_row.dart';
import '../widgets/task_completion.dart';
import '../widgets/task_command_button.dart';
import '../widgets/dashboard_wallpaper_background.dart';
import 'day_view.dart';
import 'week_view.dart';
import 'month_view.dart';
import 'year_view.dart';
import 'task_screen.dart';
import 'journal_view.dart';
import 'streak_view.dart';
import 'log_earn_view.dart';
import 'journey_timeline_view.dart';
import 'instruction_dashboard_view.dart';
import 'goal_dashboard_view.dart';
import 'reward_money_history_view.dart';
import 'motivation_motto_dashboard_view.dart';
import 'voice_tasks_screen.dart';
import 'cloud_conflicts_screen.dart';
import 'local_web_view.dart';
import 'daily_trackers_view.dart';

const _todayTaskPreviewLimit = 3;
const _todayMaxWidth = 840.0;

ThemeData _planningTheme(BuildContext context) {
  final theme = Theme.of(context);
  final dark = theme.brightness == Brightness.dark;
  final page = dark ? const Color(0xFF1A1B19) : const Color(0xFFF6F5F1);
  final surface = dark ? const Color(0xFF222320) : const Color(0xFFFEFDF9);
  final raised = dark ? const Color(0xFF2C2D29) : const Color(0xFFEDEBE5);
  final ink = dark ? const Color(0xFFF2F0EA) : const Color(0xFF24241F);
  final muted = dark ? const Color(0xFFB9B8AF) : const Color(0xFF605E54);
  final hairline = ink.withValues(alpha: 0.10);
  final primary = theme.colorScheme.primary;
  final onPrimary =
      primary.computeLuminance() > 0.179 ? Colors.black : Colors.white;
  final buttonLabel =
      theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w500);
  final controlShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(8),
  );

  return theme.copyWith(
    scaffoldBackgroundColor: page,
    colorScheme: theme.colorScheme.copyWith(
      surface: surface,
      surfaceContainerLow: surface,
      surfaceContainer: raised,
      surfaceContainerHigh: raised,
      surfaceContainerHighest: raised,
      onSurface: ink,
      onSurfaceVariant: muted,
      onPrimary: onPrimary,
      outline: muted,
      outlineVariant: hairline,
    ),
    textTheme: theme.textTheme.apply(bodyColor: ink, displayColor: ink),
    iconTheme: theme.iconTheme.copyWith(color: muted, size: 20),
    dividerTheme: DividerThemeData(color: hairline, thickness: 1, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: page,
      foregroundColor: ink,
      titleTextStyle: theme.textTheme.headlineSmall
          ?.copyWith(color: ink, fontWeight: FontWeight.w500),
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      iconTheme: IconThemeData(color: muted, size: 20),
      actionsIconTheme: IconThemeData(color: muted, size: 20),
    ),
    cardTheme: CardThemeData(
      color: surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: hairline),
        borderRadius: BorderRadius.circular(12),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        foregroundColor: onPrimary,
        backgroundColor: primary,
        minimumSize: const Size(48, 48),
        shape: controlShape,
        iconSize: 20,
        textStyle: buttonLabel,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: ink,
        minimumSize: const Size(48, 48),
        side: BorderSide(color: muted.withValues(alpha: 0.45)),
        shape: controlShape,
        iconSize: 20,
        textStyle: buttonLabel,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: ink,
        shape: controlShape,
        textStyle: buttonLabel,
      ),
    ),
    chipTheme: theme.chipTheme.copyWith(
      backgroundColor: surface,
      selectedColor: primary,
      checkmarkColor: onPrimary,
      side: BorderSide(color: hairline),
      shape: controlShape,
    ),
  );
}

void openPage(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

class TodayView extends StatefulWidget {
  const TodayView({super.key, required this.service, this.now});
  final HiveService service;
  final DateTime Function()? now;
  @override
  State<TodayView> createState() => _TodayViewState();
}

class _TodayViewState extends State<TodayView> with WidgetsBindingObserver {
  late DateTime _day;
  Timer? _midnight;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshDate();
  }

  void _refreshDate() {
    _day = DateUtils.dateOnly(widget.now?.call() ?? DateTime.now());
    _midnight?.cancel();
    _midnight = Timer(
        DateTime(_day.year, _day.month, _day.day + 1)
                .difference(widget.now?.call() ?? DateTime.now()) +
            const Duration(seconds: 1), () {
      if (mounted) setState(_refreshDate);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) setState(_refreshDate);
  }

  @override
  void dispose() {
    _midnight?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _edit(Task task) => showTaskFormDialog(context,
      date: _day,
      initialTask: task,
      title: 'Edit task',
      actionLabel: 'Save task',
      onSave: (updated) => widget.service.saveTaskChanges(task, updated));

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final gutter = ((constraints.maxWidth - _todayMaxWidth) / 2)
                  .clamp(0.0, double.infinity) +
              16;
          final theme = _planningTheme(context);
          final hasSharedWallpaper =
              DashboardWallpaperBackground.isPresent(context);
          return Theme(
              data: theme,
              child: Scaffold(
                extendBodyBehindAppBar: true,
                backgroundColor: hasSharedWallpaper ? Colors.transparent : null,
                appBar: AppBar(
                    centerTitle: false,
                    backgroundColor: Colors.transparent,
                    flexibleSpace: ColoredBox(
                      color:
                          theme.scaffoldBackgroundColor.withValues(alpha: 0.64),
                    ),
                    titleSpacing: gutter,
                    actionsPadding: EdgeInsetsDirectional.only(end: gutter - 8),
                    title: const Text('Today'),
                    actions: [
                      IconButton(
                          tooltip: 'Journal: write a reflection for this date',
                          onPressed: () => openPage(
                              context,
                              JournalView(
                                  hiveService: widget.service,
                                  initialDate: _day)),
                          icon: const Icon(Icons.edit_note_outlined)),
                      TaskCommandButton(service: widget.service),
                    ]),
                body: ValueListenableBuilder(
                    valueListenable: widget.service.getBoxListenable(),
                    builder: (context, _, __) {
                      final history = widget.service.getAllTasksByDate();
                      final tasks = widget.service
                          .getMasterTaskOccurrencesForDate(_day,
                              taskHistory: history)
                          .where((t) =>
                              t.status != 'Cancelled' &&
                              (t.repeatTask ||
                                  DateUtils.isSameDay(t.dueDate, _day)) &&
                              (!t.repeatTask || t.routineEnabled))
                          .toList()
                        ..sort((a, b) =>
                            (widget.service.getTaskScheduledStartMinutes(a) ??
                                    1440)
                                .compareTo(widget.service
                                        .getTaskScheduledStartMinutes(b) ??
                                    1440));
                      final overdue = history.values
                          .expand((tasks) => tasks)
                          .where((t) =>
                              !t.repeatTask &&
                              !taskCompleted(t) &&
                              t.status != 'Cancelled' &&
                              DateUtils.dateOnly(t.dueDate).isBefore(_day) &&
                              !widget.service.isDailyJournalTask(t))
                          .toList()
                        ..sort((a, b) => a.dueDate.compareTo(b.dueDate));
                      final pending =
                          tasks.where((t) => !taskCompleted(t)).toList();
                      final done = tasks.length - pending.length;
                      final motto = widget.service.getNextMotivationMotto();
                      final contentTop = MediaQuery.paddingOf(context).top + 8;
                      final content = Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints:
                              const BoxConstraints(maxWidth: _todayMaxWidth),
                          child: ListView(
                            padding:
                                EdgeInsets.fromLTRB(16, contentTop, 16, 24),
                            children: [
                              Material(
                                color: theme.colorScheme.surface
                                    .withValues(alpha: 0.86),
                                borderRadius: BorderRadius.circular(12),
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Semantics(
                                        header: true,
                                        child: Text(
                                          MaterialLocalizations.of(context)
                                              .formatFullDate(_day),
                                          style: (constraints.maxWidth >= 640
                                                  ? theme
                                                      .textTheme.headlineMedium
                                                  : theme
                                                      .textTheme.headlineSmall)
                                              ?.copyWith(
                                                  fontWeight: FontWeight.w500),
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      Align(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: FilledButton.icon(
                                          onPressed: () =>
                                              showQuickAddTaskDialog(context,
                                                  _day, widget.service),
                                          icon: const Icon(Icons.add),
                                          label: const Text('Add task'),
                                        ),
                                      ),
                                      const SizedBox(height: 16),
                                      const Divider(),
                                      const SizedBox(height: 12),
                                      Semantics(
                                        header: true,
                                        child: Text(
                                          pending.isEmpty
                                              ? (tasks.isEmpty
                                                  ? 'No tasks planned'
                                                  : 'All planned tasks complete')
                                              : 'Next up',
                                          style: theme.textTheme.titleMedium
                                              ?.copyWith(
                                                  fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      for (final task in pending
                                          .take(_todayTaskPreviewLimit))
                                        TaskRow(
                                            key: ValueKey(task.id),
                                            task: task,
                                            date: _day,
                                            service: widget.service,
                                            compact: true,
                                            emphasizeSchedule: true,
                                            onEdit: () => _edit(task)),
                                      if (pending.length >
                                          _todayTaskPreviewLimit)
                                        ExpansionTile(
                                            tilePadding: EdgeInsets.zero,
                                            title: Text(
                                                'Show ${pending.length - _todayTaskPreviewLimit} more tasks'),
                                            children: [
                                              for (final task in pending
                                                  .skip(_todayTaskPreviewLimit))
                                                TaskRow(
                                                    key: ValueKey(task.id),
                                                    task: task,
                                                    date: _day,
                                                    service: widget.service,
                                                    compact: true,
                                                    emphasizeSchedule: true,
                                                    onEdit: () => _edit(task)),
                                            ]),
                                      if (overdue.isNotEmpty)
                                        ExpansionTile(
                                            tilePadding: EdgeInsets.zero,
                                            title: Text(
                                                'Overdue (${overdue.length})'),
                                            subtitle: const Text(
                                                'Review, complete or move to another day'),
                                            children: [
                                              for (final task
                                                  in overdue.take(5))
                                                TaskRow(
                                                    key: ValueKey(
                                                        'overdue-${task.id}'),
                                                    task: task,
                                                    date: task.dueDate,
                                                    service: widget.service,
                                                    compact: true,
                                                    emphasizeSchedule: true,
                                                    onEdit: () => _edit(task)),
                                              TextButton(
                                                  onPressed: () => openPage(
                                                      context,
                                                      TaskScreen(
                                                          date: _day,
                                                          hiveService:
                                                              widget.service,
                                                          initialFilter:
                                                              'Overdue')),
                                                  child: const Text(
                                                      'View all overdue tasks')),
                                            ]),
                                      if (tasks.isNotEmpty) ...[
                                        const SizedBox(height: 8),
                                        Text(
                                          '$done of ${tasks.length} tasks completed',
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ]),
                                        ),
                                        const SizedBox(height: 8),
                                        LinearProgressIndicator(
                                          value: done / tasks.length,
                                          minHeight: 4,
                                          borderRadius:
                                              BorderRadius.circular(4),
                                          semanticsLabel:
                                              'Today task completion',
                                        ),
                                        const SizedBox(height: 8),
                                      ],
                                      const SizedBox(height: 8),
                                      Align(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: OutlinedButton.icon(
                                            onPressed: () => openPage(
                                                context,
                                                JournalView(
                                                    hiveService: widget.service,
                                                    initialDate: _day)),
                                            icon: const Icon(
                                                Icons.edit_note_outlined),
                                            label:
                                                const Text('Reflect on today')),
                                      ),
                                      if (motto != null)
                                        Padding(
                                            padding: const EdgeInsets.symmetric(
                                                vertical: 20),
                                            child: Text(motto.quote,
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodyLarge)),
                                      if (done > 0) ...[
                                        const SizedBox(height: 8),
                                        ExpansionTile(
                                            tilePadding: EdgeInsets.zero,
                                            title: Text('Completed ($done)'),
                                            children: tasks
                                                .where(taskCompleted)
                                                .map((task) => TaskRow(
                                                    task: task,
                                                    date: _day,
                                                    service: widget.service,
                                                    compact: true,
                                                    emphasizeSchedule: true,
                                                    onEdit: () => _edit(task)))
                                                .toList()),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                      if (hasSharedWallpaper) return content;

                      final palette = widget.service.getDashboardPalette();
                      return DashboardWallpaperBackground(
                        palette: palette,
                        style: DashboardThemeStyle.of(
                            widget.service.getDashboardTheme(),
                            palette: palette),
                        child: content,
                      );
                    }),
              ));
        },
      );
}

class PlanView extends StatefulWidget {
  const PlanView({super.key, required this.service});
  final HiveService service;
  @override
  State<PlanView> createState() => _PlanViewState();
}

class _PlanViewState extends State<PlanView> {
  static const _periods = ['Day', 'Week', 'Month', 'Year'];

  int _scale = 2;
  DateTime _date = clampCalendarDate(DateTime.now());

  void _selectDate(DateTime date) =>
      setState(() => _date = clampCalendarDate(date));

  void _openDay(DateTime date) {
    setState(() {
      _date = clampCalendarDate(date);
      _scale = 0;
    });
  }

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: firstCalendarDate,
      lastDate: lastCalendarDate,
    );
    if (date != null && mounted) _selectDate(date);
  }

  DateTime? _shiftDate(int direction) {
    switch (_scale) {
      case 0:
        final shifted = addCalendarDays(_date, direction);
        return isSupportedCalendarDate(shifted) ? shifted : null;
      case 1:
        final shifted = addCalendarDays(_date, direction * 7);
        return isSupportedCalendarDate(startOfCalendarWeek(shifted))
            ? clampCalendarDate(shifted)
            : null;
      case 2:
        final month = DateTime(_date.year, _date.month + direction, 1);
        if (!isSupportedCalendarDate(month)) return null;
        final lastDay = DateTime(month.year, month.month + 1, 0).day;
        return DateTime(month.year, month.month, _date.day.clamp(1, lastDay));
      default:
        final year = _date.year + direction;
        if (!isSupportedCalendarDate(DateTime(year))) return null;
        final lastDay = DateTime(year, _date.month + 1, 0).day;
        return DateTime(year, _date.month, _date.day.clamp(1, lastDay));
    }
  }

  String _selectedPeriodLabel() {
    const months = [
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
      'Dec',
    ];
    if (_scale == 3) return '${_date.year}';
    if (_scale == 2) return '${months[_date.month - 1]} ${_date.year}';
    if (_scale == 1) {
      final start = startOfCalendarWeek(_date);
      final end = clampCalendarDate(addCalendarDays(start, 6));
      return '${start.day} ${months[start.month - 1]} – ${end.day} ${months[end.month - 1]} ${end.year}';
    }
    return '${_date.day} ${months[_date.month - 1]} ${_date.year}';
  }

  @override
  Widget build(BuildContext context) {
    final planningTheme = _planningTheme(context);
    final theme = DashboardWallpaperBackground.isPresent(context)
        ? planningTheme.copyWith(scaffoldBackgroundColor: Colors.transparent)
        : planningTheme;
    final scheme = theme.colorScheme;
    final period = _periods[_scale].toLowerCase();
    final previous = _shiftDate(-1);
    final next = _shiftDate(1);
    return Theme(
      data: theme,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1080),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Semantics(
                                header: true,
                                child: Text(
                                  'Plan',
                                  style: theme.textTheme.headlineSmall
                                      ?.copyWith(fontWeight: FontWeight.w500),
                                ),
                              ),
                            ),
                            if (_scale == 0)
                              TaskCommandButton(service: widget.service),
                            TextButton(
                              onPressed: () => _selectDate(DateTime.now()),
                              child: const Text('Today'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        LayoutBuilder(
                            builder: (context, constraints) => Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 16,
                                  runSpacing: 4,
                                  children: [
                                    SizedBox(
                                      width: constraints.maxWidth >= 640
                                          ? 352
                                          : constraints.maxWidth,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: scheme.surface,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                              color: scheme.outlineVariant),
                                        ),
                                        child: Row(
                                          children: [
                                            IconButton(
                                              tooltip: 'Previous $period',
                                              onPressed: previous == null
                                                  ? null
                                                  : () => _selectDate(previous),
                                              icon: const Icon(
                                                  Icons.chevron_left),
                                            ),
                                            Expanded(
                                              child: Tooltip(
                                                message: 'Choose a date',
                                                child: TextButton(
                                                  onPressed: _pickDate,
                                                  child: Text(
                                                    _selectedPeriodLabel(),
                                                    textAlign: TextAlign.center,
                                                    style: const TextStyle(
                                                      fontFeatures: [
                                                        FontFeature
                                                            .tabularFigures()
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                            IconButton(
                                              tooltip: 'Next $period',
                                              onPressed: next == null
                                                  ? null
                                                  : () => _selectDate(next),
                                              icon: const Icon(
                                                  Icons.chevron_right),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    Wrap(
                                      spacing: 4,
                                      runSpacing: 4,
                                      children: [
                                        for (var i = 0;
                                            i < _periods.length;
                                            i++)
                                          ChoiceChip(
                                            label: Text(_periods[i]),
                                            labelStyle: TextStyle(
                                              fontWeight: FontWeight.w500,
                                              color: _scale == i
                                                  ? scheme.onPrimary
                                                  : scheme.onSurface,
                                            ),
                                            tooltip:
                                                'Show ${_periods[i].toLowerCase()} calendar',
                                            selected: _scale == i,
                                            onSelected: (_) =>
                                                setState(() => _scale = i),
                                          ),
                                      ],
                                    ),
                                  ],
                                )),
                      ],
                    ),
                  ),
                  const Divider(indent: 16, endIndent: 16),
                  Expanded(
                    child: KeyedSubtree(
                      key: ValueKey(_scale),
                      child: switch (_scale) {
                        0 => DayView(
                            hiveService: widget.service,
                            initialDate: _date,
                            onDateChanged: _selectDate,
                            showPeriodControls: false),
                        1 => WeekView(
                            hiveService: widget.service,
                            initialDate: _date,
                            onDateChanged: _selectDate,
                            onOpenDate: _openDay,
                            showPeriodControls: false),
                        2 => MonthView(
                            hiveService: widget.service,
                            initialDate: _date,
                            onDateChanged: _selectDate,
                            onOpenDate: _openDay,
                            showPeriodControls: false),
                        _ => YearView(
                            hiveService: widget.service,
                            initialDate: _date,
                            onDateChanged: _selectDate,
                            onOpenDate: _openDay,
                            showPeriodControls: false),
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class MoreView extends StatefulWidget {
  const MoreView({super.key, required this.service, this.localWeb});
  final HiveService service;
  final LocalWebController? localWeb;
  @override
  State<MoreView> createState() => _MoreViewState();
}

class _MoreViewState extends State<MoreView> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    final recordingSupported = OfflineVoiceService.recordingSupported;
    final commandLabel = recordingSupported ? 'Add by voice' : 'Type a command';
    final commandIcon =
        recordingSupported ? Icons.mic_outlined : Icons.keyboard_outlined;
    VoidCallback open(Widget Function() buildPage) =>
        () => openPage(context, buildPage());
    final groups = <String, List<(String, String, IconData, VoidCallback)>>{
      'Plan and act': [
        (
          'Tasks',
          'Find, edit and organize all tasks',
          Icons.task_alt,
          open(() => TaskScreen(date: DateTime.now(), hiveService: service))
        ),
        (
          'Routines and streaks',
          'Build habits with a daily checklist',
          Icons.repeat,
          open(() => StreakView(hiveService: service))
        ),
        (
          'Instructions',
          'Manage rules and task checklists',
          Icons.rule,
          open(() => InstructionDashboardView(hiveService: service))
        ),
        (
          commandLabel,
          recordingSupported
              ? 'Record or type task commands'
              : 'Use typed task commands. Voice recording requires Android or Windows.',
          commandIcon,
          open(() => VoiceTasksScreen(hiveService: service))
        ),
        (
          'Magic Todo',
          'Rewrite, check tone, explain and compare decisions',
          Icons.auto_awesome_outlined,
          () => openMagicTodoLanguageTools(context, service)
        ),
      ],
      'Reflect': [
        (
          'Daily trackers',
          'Water, mood, energy, daily note and focus timer',
          Icons.monitor_heart_outlined,
          open(() => DailyTrackersView(store: service))
        ),
        (
          'Journal',
          'Write and revisit daily reflections',
          Icons.edit_note_outlined,
          open(() => JournalView(hiveService: service))
        ),
        (
          'Journey',
          'Remember milestones and meaningful moments',
          Icons.timeline,
          open(() => JourneyTimelineView(hiveService: service))
        ),
        (
          'Motivation',
          'Quotes and optional reminders',
          Icons.lightbulb_outline,
          open(() => MotivationMottoDashboardView(hiveService: service))
        ),
      ],
      'Rewards': [
        (
          'Log & Earn',
          'Review completed tasks and earned rewards',
          Icons.checklist,
          open(() => LogEarnView(hiveService: service))
        ),
        (
          'Reward goals',
          'Plan what you are saving towards',
          Icons.flag_outlined,
          open(() => GoalDashboardView(hiveService: service))
        ),
        (
          'Reward budget',
          'Track reward money and spending',
          Icons.account_balance_wallet_outlined,
          open(() => RewardMoneyHistoryView(hiveService: service))
        ),
      ],
      'Preferences': [
        if (widget.localWeb case final controller?)
          (
            'Local Web',
            'Use your laptop on the same Wi-Fi or phone hotspot',
            Icons.devices_outlined,
            open(() => LocalWebView(controller: controller))
          ),
        (
          'Settings',
          'Appearance, text size, start screen and reminders',
          Icons.settings_outlined,
          open(() => SettingsView(service: service))
        ),
      ],
    };
    final query = _search.text.trim().toLowerCase();
    final filtered = groups.map((group, items) => MapEntry(
        group,
        items
            .where((item) =>
                '$group ${item.$1} ${item.$2}'.toLowerCase().contains(query))
            .toList()))
      ..removeWhere((_, items) => items.isEmpty);
    final quickAccess = <(String, IconData, Widget Function())>[
      (
        'Tasks',
        Icons.task_alt,
        () => TaskScreen(date: DateTime.now(), hiveService: service)
      ),
      (
        'Journal',
        Icons.edit_note_outlined,
        () => JournalView(hiveService: service)
      ),
      (commandLabel, commandIcon, () => VoiceTasksScreen(hiveService: service)),
      if (widget.localWeb case final controller?)
        (
          'Local Web',
          Icons.devices_outlined,
          () => LocalWebView(controller: controller)
        ),
      (
        'Settings',
        Icons.settings_outlined,
        () => SettingsView(service: service)
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('More'), actions: [
        IconButton(
            tooltip: 'Open Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => openPage(context, SettingsView(service: service))),
      ]),
      body: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: ListView(
            key: const PageStorageKey('more-features'),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              TextField(
                controller: _search,
                textInputAction: TextInputAction.search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                    labelText: 'Find a feature',
                    filled: true,
                    fillColor: Theme.of(context).colorScheme.surface,
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear feature search',
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(_search.clear))),
              ),
              if (query.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 16, bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          'Quick access',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final item in quickAccess)
                            ActionChip(
                              avatar: Icon(item.$2, size: 18),
                              label: Text(item.$1),
                              onPressed: () => openPage(context, item.$3()),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              if (filtered.isEmpty)
                Card(
                  margin: const EdgeInsets.only(top: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          liveRegion: true,
                          child: const Text('No matching features'),
                        ),
                        const Text(
                            'Try searching for Tasks, Journal, or Settings.'),
                        TextButton(
                          onPressed: () => setState(_search.clear),
                          child: const Text('Show all features'),
                        ),
                      ],
                    ),
                  ),
                ),
              for (final group in filtered.entries) ...[
                Padding(
                    padding: const EdgeInsets.only(top: 16, bottom: 8),
                    child: Semantics(
                        header: true,
                        child: Text(group.key,
                            style: Theme.of(context).textTheme.titleMedium))),
                Card(
                  margin: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (final (index, item) in group.value.indexed) ...[
                        if (index > 0) const Divider(indent: 16, endIndent: 16),
                        ListTile(
                          minVerticalPadding: 8,
                          leading: Icon(item.$3, size: 20),
                          title: Text(item.$1),
                          subtitle: Text(item.$2),
                          trailing: const Icon(Icons.chevron_right, size: 20),
                          onTap: item.$4,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class SettingsView extends StatelessWidget {
  const SettingsView({super.key, required this.service});
  final HiveService service;

  Future<void> _connectSync(BuildContext context) async {
    final formKey = GlobalKey<FormState>();
    var input = '';
    void submit(BuildContext dialogContext) {
      if (formKey.currentState?.validate() != true) return;
      formKey.currentState!.save();
      Navigator.pop(dialogContext, input);
    }

    final token = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Connect cloud sync'),
        scrollable: true,
        content: Form(
          key: formKey,
          child: TextFormField(
            autofocus: true,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              labelText: 'Sync token',
              helperText: 'Paste the token from your sync server.',
              helperMaxLines: 3,
              errorMaxLines: 3,
            ),
            validator: (value) =>
                (value?.trim().isEmpty ?? true) ? 'Enter a sync token.' : null,
            onSaved: (value) => input = value!.trim(),
            onFieldSubmitted: (_) => submit(dialogContext),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => submit(dialogContext),
            child: const Text('Connect'),
          ),
        ],
      ),
    );
    if (token == null || !context.mounted) return;
    try {
      await service.connectCloudSync(token);
    } on CloudSyncException catch (error) {
      if (context.mounted &&
          service.cloudSyncState.value != CloudSyncState.failed) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
      return;
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Could not complete cloud sync. Check the server and retry.'),
        ));
      }
    }
  }

  Future<void> _save(
      BuildContext context, Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not save settings. Please retry.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ValueListenableBuilder(
          valueListenable: service.getBoxListenable(),
          builder: (context, _, __) => Align(
              alignment: AlignmentDirectional.topStart,
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                      children: [
                        _SettingsSection(title: 'Appearance', children: [
                          SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('Use system appearance'),
                              value: service.getFollowSystemTheme(),
                              onChanged: (value) => _save(context,
                                  () => service.setFollowSystemTheme(value))),
                          if (!service.getFollowSystemTheme())
                            DropdownButtonFormField<DashboardThemeType>(
                                isExpanded: true,
                                initialValue: service.getDashboardTheme(),
                                decoration:
                                    const InputDecoration(labelText: 'Theme'),
                                items: DashboardThemeType.values
                                    .map((theme) => DropdownMenuItem(
                                        value: theme, child: Text(theme.label)))
                                    .toList(),
                                onChanged: (value) {
                                  if (value != null) {
                                    _save(context,
                                        () => service.setDashboardTheme(value));
                                  }
                                }),
                          const SizedBox(height: 16),
                          DropdownButtonFormField<DashboardPaletteType>(
                              isExpanded: true,
                              initialValue: service.getDashboardPalette(),
                              decoration: const InputDecoration(
                                  labelText: 'Accent palette'),
                              items: DashboardPaletteType.values
                                  .map((palette) => DropdownMenuItem(
                                      value: palette,
                                      child: Text(palette.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis)))
                                  .toList(),
                              onChanged: (value) {
                                if (value != null) {
                                  _save(context,
                                      () => service.setDashboardPalette(value));
                                }
                              }),
                          const SizedBox(height: 16),
                          DropdownButtonFormField<AppFontScale>(
                              isExpanded: true,
                              initialValue: service.getAppFontScale(),
                              decoration:
                                  const InputDecoration(labelText: 'Text size'),
                              items: AppFontScale.values
                                  .map((scale) => DropdownMenuItem(
                                      value: scale, child: Text(scale.label)))
                                  .toList(),
                              onChanged: (value) {
                                if (value != null) {
                                  _save(context,
                                      () => service.setAppFontScale(value));
                                }
                              }),
                        ]),
                        const SizedBox(height: 16),
                        _SettingsSection(
                            title: 'Startup and reminders',
                            children: [
                              DropdownButtonFormField<int>(
                                  isExpanded: true,
                                  initialValue: service.getStartScreen(),
                                  decoration: const InputDecoration(
                                      labelText: 'Open the app on'),
                                  items: [
                                    for (var i = 0; i < 4; i++)
                                      DropdownMenuItem(
                                          value: i,
                                          child: Text([
                                            'Today',
                                            'Plan',
                                            'Progress',
                                            'More'
                                          ][i]))
                                  ],
                                  onChanged: (value) {
                                    if (value != null) {
                                      _save(context,
                                          () => service.setStartScreen(value));
                                    }
                                  }),
                              const SizedBox(height: 24),
                              ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: const Text('Motivation and reminders'),
                                  subtitle: const Text(
                                      'Optional reminders, frequency and quotes'),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () => openPage(
                                      context,
                                      MotivationMottoDashboardView(
                                          hiveService: service))),
                            ]),
                        if (service.unavailableAttachmentCount > 0)
                          const ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text('Some images need recovery'),
                            subtitle: Text(
                              'Restore the matching attachments folder with your database, then reopen Momentum. If you still have an original image, try selecting it again.',
                            ),
                          ),
                        if (service.cloudSyncAvailable)
                          ListenableBuilder(
                            listenable: Listenable.merge([
                              service.cloudSyncState,
                              service.cloudSyncCredentialState,
                            ]),
                            builder: (context, _) {
                              final state = service.cloudSyncState.value;
                              final credential =
                                  service.cloudSyncCredentialState.value;
                              final credentialStatus = switch (credential) {
                                CloudSyncCredentialState.sessionOnly =>
                                  'Connected for this session. Enter your sync token again after restarting.',
                                CloudSyncCredentialState.saving =>
                                  'Saving the sync token securely…',
                                CloudSyncCredentialState.saveFailed =>
                                  'Could not save the sync token securely. This session is active. Retry saving the token before restarting.',
                                CloudSyncCredentialState.saved => null,
                              };
                              final status = switch (state) {
                                CloudSyncState.disconnected => 'Disconnected',
                                CloudSyncState.connecting => 'Connecting…',
                                CloudSyncState.synchronizing =>
                                  'Synchronizing…',
                                CloudSyncState.connected => credentialStatus ??
                                    'Connected and synchronized',
                                CloudSyncState.connectedWithIssues =>
                                  '${credentialStatus ?? 'Connected.'} Some remote records or pending changes need review.',
                                CloudSyncState.failed => service
                                        .cloudSyncError ??
                                    'Synchronization failed. Retry available.',
                              };
                              final retry = state == CloudSyncState.failed;
                              final retryDisconnect =
                                  retry && service.cloudDisconnectRetryNeeded;
                              final review =
                                  state == CloudSyncState.connectedWithIssues;
                              final busy = state == CloudSyncState.connecting ||
                                  state == CloudSyncState.synchronizing;
                              final canConnect =
                                  retry || state == CloudSyncState.disconnected;
                              final showCredentialRetry = (state ==
                                          CloudSyncState.connected ||
                                      review) &&
                                  (credential ==
                                          CloudSyncCredentialState.saveFailed ||
                                      credential ==
                                          CloudSyncCredentialState.saving);
                              final tile = ListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(retry || review
                                    ? 'Retry cloud sync'
                                    : 'Cloud sync'),
                                subtitle: Semantics(
                                  liveRegion: true,
                                  child: Text(status),
                                ),
                                trailing: busy
                                    ? const ExcludeSemantics(
                                        child: SizedBox.square(
                                          dimension: 20,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2),
                                        ),
                                      )
                                    : state == CloudSyncState.connected ||
                                            review ||
                                            retry
                                        ? PopupMenuButton<void>(
                                            tooltip: 'Cloud sync options',
                                            itemBuilder: (context) => [
                                              PopupMenuItem<void>(
                                                onTap:
                                                    service.disconnectCloudSync,
                                                child: const Text(
                                                    'Disconnect and forget token'),
                                              ),
                                            ],
                                          )
                                        : const Icon(Icons.cloud_outlined),
                                onTap: review
                                    ? service.pullCloudTasks
                                    : canConnect
                                        ? () => _connectSync(context)
                                        : null,
                              );
                              if (retryDisconnect) {
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    tile,
                                    TextButton(
                                      onPressed: service.disconnectCloudSync,
                                      child: const Text('Retry disconnect'),
                                    ),
                                  ],
                                );
                              }
                              if (!showCredentialRetry) return tile;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  tile,
                                  TextButton(
                                    onPressed: credential ==
                                            CloudSyncCredentialState.saveFailed
                                        ? service
                                            .retryCloudCredentialPersistence
                                        : null,
                                    child:
                                        const Text('Retry saving sync token'),
                                  ),
                                ],
                              );
                            },
                          ),
                        if (service.cloudSyncAvailable &&
                            service.cloudTaskConflicts.isNotEmpty)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Review sync conflicts'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => openPage(context,
                                CloudConflictsScreen(service: service)),
                          ),
                        if (service.cloudSyncAvailable &&
                            service.legacyCloudConflictCount > 0)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title:
                                const Text('Legacy sync records need review'),
                            subtitle: Text(
                                '${service.legacyCloudConflictCount} shared remote task keys were set aside. '
                                'Local tasks were kept. Compare server records and backups before restoring their history.'),
                          ),
                        const Padding(
                            padding: EdgeInsets.symmetric(vertical: 12),
                            child:
                                Text('Reward money is for personal tracking.')),
                      ])))));
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child:
                    Text(title, style: Theme.of(context).textTheme.titleMedium),
              ),
              const SizedBox(height: 12),
              ...children,
            ],
          ),
        ),
      );
}
