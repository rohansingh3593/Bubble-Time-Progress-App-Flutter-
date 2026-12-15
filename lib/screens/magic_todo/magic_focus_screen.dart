import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/task_step.dart';
import 'magic_todo_layout.dart';

class MagicFocusScreen extends StatefulWidget {
  const MagicFocusScreen({
    super.key,
    required this.title,
    required this.steps,
    required this.isPreview,
    this.onFinishStep,
  }) : assert(steps.length > 0);

  final String title;
  final List<TaskStep> steps;
  final bool isPreview;
  final Future<void> Function(TaskStep step, int? actualMinutes)? onFinishStep;

  @override
  State<MagicFocusScreen> createState() => _MagicFocusScreenState();
}

class _MagicFocusScreenState extends State<MagicFocusScreen>
    with WidgetsBindingObserver {
  final _watch = Stopwatch();
  Timer? _ticker;
  int _completed = 0;
  bool _leaving = false;
  bool _savingStep = false;
  String? _saveError;
  bool get _finished => _completed == widget.steps.length;
  bool get _hasSession =>
      _watch.elapsedMilliseconds > 0 ||
      _watch.isRunning ||
      (_completed > 0 && !_finished);
  TaskStep get _current => widget.steps[_completed];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _tick();
  }

  void _tick() {
    if (!mounted || _finished) return;
    setState(() {
      if (_watch.elapsed.inSeconds >= _current.minutes * 60) _stopTimer();
    });
  }

  void _stopTimer() {
    _watch.stop();
    _ticker?.cancel();
    _ticker = null;
  }

  void _toggleTimer() {
    setState(() {
      if (_watch.isRunning) {
        _stopTimer();
      } else {
        if (_watch.elapsed.inSeconds >= _current.minutes * 60) _watch.reset();
        _watch.start();
        _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      }
    });
  }

  Future<void> _completeStep() async {
    if (_savingStep || _finished) return;
    _stopTimer();
    if (widget.onFinishStep case final finish?) {
      final elapsedSeconds = _watch.elapsed.inSeconds;
      setState(() {
        _savingStep = true;
        _saveError = null;
      });
      try {
        await finish(_current,
            elapsedSeconds == 0 ? null : (elapsedSeconds / 60).ceil());
      } catch (_) {
        if (mounted) {
          setState(() {
            _savingStep = false;
            _saveError = 'Could not save this subtask. Try Finish step again.';
          });
        }
        return;
      }
      if (!mounted) return;
    }
    setState(() {
      _savingStep = false;
      _watch.reset();
      _completed++;
    });
  }

  Future<void> _exit() async {
    if (_leaving || _savingStep) return;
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
    final total = widget.steps.length;
    final seconds = _finished ? 0 : _current.minutes * 60;
    final remaining = (seconds - _watch.elapsed.inSeconds).clamp(0, seconds);
    final countdown = '${(remaining ~/ 60).toString().padLeft(2, '0')}:'
        '${(remaining % 60).toString().padLeft(2, '0')}';
    final timerLabel = _watch.isRunning
        ? 'Pause'
        : remaining == 0
            ? 'Restart timer'
            : _watch.elapsedMilliseconds > 0
                ? 'Resume'
                : 'Start timer';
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
                                Text(
                                  remaining == 0
                                      ? 'Time is up. Finish the step when ready.'
                                      : '${_current.minutes} min planned',
                                  style: TextStyle(
                                      color: colors.onPrimaryContainer),
                                  textAlign: TextAlign.center,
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
                              if (_finished)
                                FilledButton(
                                    onPressed: _exit,
                                    child: const Text('Back to Magic Todo'))
                              else ...[
                                FilledButton.icon(
                                  onPressed: _savingStep ? null : _toggleTimer,
                                  icon: Icon(_watch.isRunning
                                      ? Icons.pause
                                      : Icons.play_arrow_rounded),
                                  label: Text(timerLabel),
                                ),
                                OutlinedButton(
                                  onPressed: _savingStep ? null : _completeStep,
                                  child: Text(
                                      _savingStep ? 'Saving…' : 'Finish step'),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (_saveError case final error?) ...[
                          const SizedBox(height: 12),
                          MagicPanel(
                            child: Semantics(
                              liveRegion: true,
                              child: Text(error,
                                  style: TextStyle(color: colors.error)),
                            ),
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
