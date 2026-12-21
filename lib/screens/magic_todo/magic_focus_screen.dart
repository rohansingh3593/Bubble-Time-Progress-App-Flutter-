import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/magic_focus_timer.dart';
import '../../models/task_step.dart';
import '../../services/local_recovery.dart';
import 'magic_todo_layout.dart';

class MagicFocusScreen extends StatefulWidget {
  const MagicFocusScreen({
    super.key,
    required this.title,
    required this.steps,
    required this.isPreview,
    this.onFinishStep,
    this.onCheckpoint,
    this.restoredSeconds = 0,
    this.initiallySkipped = const [],
    this.onFinishTask,
    this.monotonicElapsed,
  }) : assert(steps.length > 0);

  final String title;
  final List<TaskStep> steps;
  final bool isPreview;
  final Future<void> Function(
      String? itemId, int elapsed, List<String> skipped)? onCheckpoint;
  final int restoredSeconds;
  final Future<bool> Function()? onFinishTask;
  final List<String> initiallySkipped;
  final Future<void> Function(TaskStep step, int? actualMinutes)? onFinishStep;
  final Duration Function()? monotonicElapsed;

  @override
  State<MagicFocusScreen> createState() => _MagicFocusScreenState();
}

class _MagicFocusScreenState extends State<MagicFocusScreen>
    with WidgetsBindingObserver {
  Timer? _ticker;
  late final _plan = widget.steps.toList();
  int _completed = 0;
  int _index = 0;
  late var _timer = _timerForCurrentStep(widget.restoredSeconds);
  late final List<String> _skipped = widget.initiallySkipped.toList();
  late int _checkpointSeconds = widget.restoredSeconds;
  Future<void>? _checkpointWrite;
  bool _checkpointFailed = false;
  bool _stepPersisted = false;
  bool _stale = false;
  int get _elapsed => _finished ? 0 : _timer.elapsedSeconds;
  bool _leaving = false;
  bool _savingStep = false;
  String? _saveError;
  String? _notice;
  bool get _finished => _index == _plan.length;
  bool get _hasSession => _timer.hasProgress || (_index > 0 && !_finished);
  TaskStep get _current => _plan[_index];

  MagicFocusTimer _timerForCurrentStep([int restoredSeconds = 0]) =>
      MagicFocusTimer(
        plannedSeconds: _current.minutes * 60,
        restoredSeconds: restoredSeconds,
        monotonicElapsed: widget.monotonicElapsed,
      );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _tick();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      if (!_timer.isRunning) return;
      setState(() {
        _stopTimer();
        _notice =
            'Timer paused when Momentum left the foreground. Resume when ready.';
      });
      unawaited(_checkpointAfterPending());
    }
  }

  void _tick() {
    if (!mounted || _finished) return;
    setState(() {
      if (_timer.isExpired) _stopTimer();
    });
    if (!_checkpointFailed &&
        (_elapsed - _checkpointSeconds >= 5 ||
            (!_timer.isRunning && _elapsed != _checkpointSeconds))) {
      unawaited(_checkpoint());
    }
  }

  Future<void> _checkpointAfterPending() async {
    await _checkpointWrite;
    if (mounted && _elapsed != _checkpointSeconds) await _checkpoint();
  }

  Future<void> _checkpoint() async {
    final save = widget.onCheckpoint;
    if (save == null ||
        _finished ||
        _leaving ||
        _savingStep ||
        _stale ||
        _checkpointWrite != null) {
      return;
    }
    final value = _elapsed;
    final pending =
        Future.sync(() => save(_current.id, value, List.of(_skipped)))
            .then<void>((_) {
      _checkpointSeconds = value;
      if (mounted && _checkpointFailed) {
        setState(() {
          _checkpointFailed = false;
          _saveError = null;
        });
      }
    }, onError: (Object error) {
      if (mounted) {
        setState(() {
          _checkpointFailed = true;
          _recordSaveFailure(error,
              'Could not save timer progress. Retry the timer save before leaving.');
        });
      }
    });
    _checkpointWrite = pending;
    await pending;
    _checkpointWrite = null;
  }

  void _recordSaveFailure(Object error, String fallback) {
    _stale = error is StaleTaskReference || error is FocusSessionChanged;
    _saveError = localWriteMessage(error, fallback);
    if (_stale) _stopTimer();
  }

  void _stopTimer() {
    _timer.pause();
    _ticker?.cancel();
    _ticker = null;
  }

  void _toggleTimer() {
    if (_savingStep || _leaving || _stale || _stepPersisted || _finished) {
      return;
    }
    setState(() {
      _notice = null;
      if (_timer.isRunning) {
        _stopTimer();
      } else {
        if (_timer.isExpired) _checkpointSeconds = 0;
        _timer.start();
        _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      }
    });
    unawaited(_checkpoint());
  }

  Future<void> _completeStep({bool skip = false}) async {
    if (_savingStep ||
        _finished ||
        _leaving ||
        _stale ||
        (skip && _stepPersisted)) {
      return;
    }
    _stopTimer();
    final actualMinutes = _timer.actualMinutes;
    final next = _index + 1 < _plan.length ? _plan[_index + 1] : null;
    setState(() {
      _savingStep = true;
      _saveError = null;
    });
    final skipped = [..._skipped, if (skip) _current.id];
    try {
      await _checkpointWrite;
      if (!skip && !_stepPersisted) {
        await widget.onFinishStep?.call(_current, actualMinutes);
        _stepPersisted = true;
      }
      await widget.onCheckpoint?.call(next?.id, 0, skipped);
    } catch (error) {
      if (mounted) {
        setState(() {
          _savingStep = false;
          _recordSaveFailure(
              error,
              skip
                  ? 'Could not skip this subtask. Try again.'
                  : _stepPersisted
                      ? 'The subtask was saved. Retry advancing the focus session.'
                      : 'Could not save this subtask. Try Finish step again.');
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _savingStep = false;
      _checkpointFailed = false;
      _stepPersisted = false;
      _notice = null;
      _checkpointSeconds = 0;
      if (skip) {
        _skipped.add(_current.id);
      } else {
        _completed++;
      }
      _index++;
      if (!_finished) _timer = _timerForCurrentStep();
    });
  }

  Future<void> _chooseStep() async {
    if (_savingStep ||
        _leaving ||
        _stale ||
        _stepPersisted ||
        _timer.isRunning ||
        _elapsed > 0) {
      return;
    }
    setState(() => _savingStep = true);
    try {
      final chosen = await showDialog<int>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
          title: const Text('Choose next step'),
          children: [
            for (var i = _index + 1; i < _plan.length; i++)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(dialogContext, i),
                child: Text(_plan[i].name),
              ),
          ],
        ),
      );
      if (!mounted || chosen == null) return;
      await _checkpointWrite;
      await widget.onCheckpoint?.call(_plan[chosen].id, 0, List.of(_skipped));
      if (mounted) {
        setState(() {
          _plan.insert(_index, _plan.removeAt(chosen));
          _timer = _timerForCurrentStep();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _recordSaveFailure(
            error, 'Could not change the focus step. Try again.'));
      }
    } finally {
      if (mounted) setState(() => _savingStep = false);
    }
  }

  Future<void> _finishTask() async {
    if (_savingStep || _leaving || _stale) return;
    setState(() => _savingStep = true);
    try {
      if (await widget.onFinishTask?.call() == true && mounted) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _recordSaveFailure(
            error, 'Could not complete the task. Try again.'));
      }
    } finally {
      if (mounted) setState(() => _savingStep = false);
    }
  }

  Future<void> _exit() async {
    if (_leaving || _savingStep) return;
    if (_stale) {
      Navigator.pop(context);
      return;
    }
    if (widget.onCheckpoint case final save?) {
      if (_finished) {
        Navigator.pop(context);
        return;
      }
      _leaving = true;
      final action = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Leave focus?'),
          content: const Text(
              'Save the current step and timer or end the session. Finished work stays checked.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Keep focusing')),
            OutlinedButton(
                onPressed: () => Navigator.pop(dialogContext, 'end'),
                child: const Text('End session')),
            FilledButton(
                onPressed: () => Navigator.pop(dialogContext, 'save'),
                child: const Text('Save and exit')),
          ],
        ),
      );
      if (!mounted) return;
      if (action == null) {
        _leaving = false;
        return;
      }
      _stopTimer();
      try {
        await _checkpointWrite;
        await save(
            action == 'save' ? _current.id : null, _elapsed, List.of(_skipped));
        if (mounted) Navigator.pop(context);
      } catch (error) {
        if (mounted) {
          setState(() => _recordSaveFailure(
              error, 'Could not save the session. Try again.'));
        }
      } finally {
        _leaving = false;
      }
      return;
    }
    if (_hasSession && !_finished) {
      _leaving = true;
      final leave = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('End this focus session?'),
          content: Text(widget.onFinishStep == null
              ? 'This session’s timer and progress will be cleared.'
              : 'Finished subtasks stay checked on your saved checklist.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep focusing'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('End session'),
            ),
          ],
        ),
      );
      _leaving = false;
      if (leave != true || !mounted) return;
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    _stopTimer();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final total = _plan.length;
    final seconds = _finished ? 0 : _current.minutes * 60;
    final remaining = (seconds - _elapsed).clamp(0, seconds);
    final countdown = '${(remaining ~/ 60).toString().padLeft(2, '0')}:'
        '${(remaining % 60).toString().padLeft(2, '0')}';
    final timerLabel = _timer.isRunning
        ? 'Pause'
        : remaining == 0
            ? 'Restart timer'
            : _timer.hasProgress
                ? 'Resume'
                : 'Start timer';
    final timerStatus = _timer.isRunning
        ? 'Timer running'
        : _timer.hasProgress
            ? 'Timer paused'
            : 'Ready to start';
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exit();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _exit},
        child: Focus(
          autofocus: true,
          skipTraversal: true,
          includeSemantics: false,
          child: MagicTodoScaffold(
            title: 'Focus',
            onBack: _exit,
            body: ListView(
              padding: const EdgeInsets.fromLTRB(16, 32, 16, 24),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        MagicPanel(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Semantics(
                                header: true,
                                child: Text(widget.title,
                                    style: theme.textTheme.headlineSmall),
                              ),
                              const SizedBox(height: 8),
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  widget.isPreview
                                      ? 'Preview session · $_completed of $total steps done'
                                      : 'Session progress · $_completed of $total steps done',
                                  style: theme.textTheme.bodyMedium,
                                ),
                              ),
                              if (_skipped.isNotEmpty)
                                Text('${_skipped.length} skipped'),
                              const SizedBox(height: 12),
                              LinearProgressIndicator(
                                value: _completed / total,
                                borderRadius: BorderRadius.circular(8),
                                minHeight: 6,
                                semanticsLabel:
                                    'Session progress, $_completed of $total steps done',
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        MagicPanel(
                          highlight: true,
                          child: Column(
                            children: [
                              Icon(
                                _finished
                                    ? Icons.check_circle_outline
                                    : Icons.hourglass_bottom_rounded,
                                color: colors.onPrimaryContainer,
                              ),
                              const SizedBox(height: 12),
                              Semantics(
                                header: true,
                                liveRegion: true,
                                child: Text(
                                  _finished
                                      ? 'Session complete'
                                      : _current.name,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.titleLarge?.copyWith(
                                      color: colors.onPrimaryContainer),
                                ),
                              ),
                              if (!_finished) ...[
                                if (_current.description.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Text(
                                    _current.description,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                        color: colors.onPrimaryContainer),
                                  ),
                                ],
                                const SizedBox(height: 14),
                                Semantics(
                                  label:
                                      '${remaining ~/ 60} minutes, ${remaining % 60} seconds left',
                                  child: ExcludeSemantics(
                                    child: Text(
                                      countdown,
                                      style: theme.textTheme.displaySmall
                                          ?.copyWith(
                                        color: colors.onPrimaryContainer,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures()
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                LinearProgressIndicator(
                                  value: remaining / seconds,
                                  color: colors.onPrimaryContainer,
                                  backgroundColor: colors.onPrimaryContainer
                                      .withValues(alpha: 0.22),
                                  borderRadius: BorderRadius.circular(8),
                                  minHeight: 5,
                                  semanticsLabel: 'Time remaining',
                                ),
                                const SizedBox(height: 8),
                                Semantics(
                                  liveRegion: true,
                                  child: Text(
                                    remaining == 0
                                        ? 'Time is up. Finish the step when ready.'
                                        : '$timerStatus · ${_current.minutes} min planned',
                                    style: TextStyle(
                                        color: colors.onPrimaryContainer),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        MagicPanel(
                          child: Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              if (_finished) ...[
                                if (widget.onFinishTask != null &&
                                    _skipped.isEmpty)
                                  FilledButton(
                                    onPressed: _savingStep || _stale
                                        ? null
                                        : _finishTask,
                                    child: const Text('Complete task'),
                                  ),
                                OutlinedButton(
                                    onPressed: _savingStep ? null : _exit,
                                    child: const Text('Back to Magic Todo'))
                              ] else ...[
                                FilledButton.icon(
                                  onPressed:
                                      _savingStep || _stale || _stepPersisted
                                          ? null
                                          : _toggleTimer,
                                  icon: Icon(_timer.isRunning
                                      ? Icons.pause
                                      : Icons.play_arrow_rounded),
                                  label: Text(timerLabel),
                                ),
                                OutlinedButton(
                                  onPressed: _savingStep || _stale
                                      ? null
                                      : _completeStep,
                                  child: Text(_savingStep
                                      ? 'Saving…'
                                      : _stepPersisted
                                          ? 'Retry advance'
                                          : 'Finish step'),
                                ),
                                TextButton(
                                  onPressed:
                                      _savingStep || _stale || _stepPersisted
                                          ? null
                                          : () => _completeStep(skip: true),
                                  child: const Text('Skip'),
                                ),
                                if (_index + 1 < _plan.length &&
                                    _elapsed == 0 &&
                                    !_timer.isRunning)
                                  TextButton(
                                    onPressed: _savingStep ? null : _chooseStep,
                                    child: const Text('Choose next step'),
                                  ),
                              ],
                            ],
                          ),
                        ),
                        if (_notice case final notice?)
                          Semantics(liveRegion: true, child: Text(notice)),
                        if (_saveError case final error?) ...[
                          const SizedBox(height: 12),
                          MagicPanel(
                            child: Column(children: [
                              Semantics(
                                liveRegion: true,
                                child: Text(error,
                                    style: TextStyle(color: colors.error)),
                              ),
                              if (_checkpointFailed && !_stale)
                                TextButton(
                                  onPressed: _savingStep ? null : _checkpoint,
                                  child: const Text('Retry timer save'),
                                ),
                            ]),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
