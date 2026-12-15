import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/task_step.dart';
import '../../services/magic_todo.dart';
import 'magic_focus_screen.dart';
import 'magic_todo_layout.dart';

class MagicApplyConflict implements Exception {
  const MagicApplyConflict();
}

Future<MagicTodoChange?> showMagicTodo(
  BuildContext context, {
  required String title,
  required String notes,
  required List<TaskStep> savedSteps,
  required int minutes,
  bool allowBreakdown = true,
  bool recurring = false,
  Future<void> Function(MagicTodoChange change)? onApply,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  return Navigator.of(context, rootNavigator: true).push<MagicTodoChange>(
    MaterialPageRoute(
      builder: (_) => MagicTodoScreen(
        title: title,
        notes: notes,
        savedSteps: savedSteps,
        minutes: minutes,
        allowBreakdown: allowBreakdown,
        recurring: recurring,
        onApply: onApply,
      ),
      fullscreenDialog: true,
    ),
  );
}

class MagicTodoScreen extends StatefulWidget {
  const MagicTodoScreen({
    super.key,
    required this.title,
    required this.notes,
    required this.savedSteps,
    required this.minutes,
    this.allowBreakdown = true,
    this.recurring = false,
    this.onApply,
    this.generate = generateMagicSuggestion,
  });

  final String title;
  final String notes;
  final List<TaskStep> savedSteps;
  final int minutes;
  final bool allowBreakdown;
  final bool recurring;
  final Future<void> Function(MagicTodoChange change)? onApply;
  final Future<MagicSuggestion> Function(MagicRequest) generate;

  @override
  State<MagicTodoScreen> createState() => _MagicTodoScreenState();
}

class _MagicTodoScreenState extends State<MagicTodoScreen> {
  late final _title = TextEditingController(text: widget.title);
  final _context = TextEditingController();
  final _result = TextEditingController();
  final _keyboardFocus = FocusNode(debugLabel: 'Magic Todo shortcuts');
  final _taskNameFocus = FocusNode(debugLabel: 'Magic Todo task name');
  final _optionsFocus = FocusNode(debugLabel: 'Magic Todo decision options');
  final _previewAnchor = GlobalKey();
  late MagicTool _tool =
      widget.allowBreakdown ? MagicTool.breakdown : MagicTool.rewrite;
  MagicDetail _detail = MagicDetail.balanced;
  MagicDetail? _generatedDetail;
  final List<_StepDraft> _steps = [];
  String? _inputError;
  String? _error;
  String? _notice;
  int _request = 0;
  bool _review = false;
  bool _loading = false;
  bool _saving = false;
  bool _confirming = false;

  bool get _breakdown => _tool == MagicTool.breakdown;
  bool get _validSteps =>
      _steps.isNotEmpty && _steps.every((step) => step.valid);
  bool get _canApply =>
      !_loading &&
      !_saving &&
      _review &&
      (_breakdown ? _validSteps : _result.text.trim().isNotEmpty);

  @override
  void dispose() {
    _title.dispose();
    _context.dispose();
    _result.dispose();
    _keyboardFocus.dispose();
    _taskNameFocus.dispose();
    _optionsFocus.dispose();
    super.dispose();
  }

  Future<bool> _confirmDiscard() async {
    if (_confirming) return false;
    _confirming = true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard this preview?'),
        content: const Text('Your suggestion and any edits will be cleared.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep editing'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    _confirming = false;
    return discard == true;
  }

  Future<void> _back() async {
    if (_saving || _confirming) return;
    if (_review ||
        _context.text.trim().isNotEmpty ||
        _title.text.trim() != widget.title.trim()) {
      if (!await _confirmDiscard()) return;
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _select(MagicTool tool) async {
    if (_tool == tool || _saving || _confirming) return;
    if (_review && !await _confirmDiscard()) return;
    if (!mounted) return;
    setState(() {
      _request++;
      _loading = false;
      _tool = tool;
      _steps.clear();
      _context.clear();
      _result.clear();
      _review = false;
      _error = null;
      _notice = null;
      _inputError = null;
    });
  }

  Future<void> _generate() async {
    if (_loading || _saving || _confirming) return;
    final title = _title.text.trim();
    final extra = _context.text.trim();
    if (title.isEmpty ||
        (_tool == MagicTool.decide && magicOptions(extra).length < 2)) {
      setState(() => _inputError = title.isEmpty
          ? 'Enter a task name to continue.'
          : 'Enter at least two different options, one per line.');
      (title.isEmpty ? _taskNameFocus : _optionsFocus).requestFocus();
      return;
    }
    if (_review && !await _confirmDiscard()) return;
    if (!mounted) return;
    _keyboardFocus.requestFocus();
    final request = ++_request;
    setState(() {
      _review = false;
      _loading = true;
      _inputError = null;
      _error = null;
      _notice = null;
    });
    try {
      final suggestion = await widget.generate((
        title: title,
        notes: widget.notes,
        context: extra,
        detail: _detail,
        tool: _tool,
      ));
      if (!mounted || request != _request) return;
      setState(() {
        _steps
          ..clear()
          ..addAll(suggestion.steps.map(_StepDraft.new));
        _result.text = suggestion.text;
        _review = true;
        _generatedDetail = _detail;
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final anchor = _previewAnchor.currentContext;
        if (anchor == null || !mounted || request != _request) return;
        Scrollable.ensureVisible(
          anchor,
          alignment: 0.08,
          duration: MediaQuery.disableAnimationsOf(anchor)
              ? Duration.zero
              : const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      });
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        _error = 'Could not create a suggestion. Your input is still here.';
      });
    }
  }

  void _cancelRequest() {
    setState(() {
      _request++;
      _loading = false;
      _notice = 'Suggestion cancelled.';
    });
  }

  Future<void> _apply() async {
    if (!_canApply || _confirming) return;
    final edit = _result.text.trim();
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _inputError = 'Enter a task name to continue.');
      _taskNameFocus.requestFocus();
      return;
    }
    final change = MagicTodoChange(
      title: _tool == MagicTool.rewrite
          ? edit
          : widget.title.trim().isEmpty
              ? title
              : null,
      note: _breakdown || _tool == MagicTool.rewrite ? null : edit,
      steps:
          _breakdown ? _steps.map((step) => step.toStep()).toList() : const [],
    );
    _keyboardFocus.requestFocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onApply?.call(change);
      if (mounted) Navigator.pop(context, change);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is MagicApplyConflict
            ? 'The task changed while this preview was open. Reopen Magic Todo to review the current task.'
            : 'Could not apply your changes. Your preview is still here. Try Apply again.';
      });
    }
  }

  void _openFocus() {
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _inputError = 'Enter a task name to continue.');
      _taskNameFocus.requestFocus();
      return;
    }
    final preview = _breakdown && _review && _validSteps;
    final steps = preview
        ? _steps.map((step) => step.toStep()).toList()
        : widget.savedSteps
            .where((step) => !step.isCompleted && !step.isCancelled)
            .toList();
    _keyboardFocus.requestFocus();
    Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => MagicFocusScreen(
        title: title,
        steps: steps.isEmpty
            ? [TaskStep(name: title, minutes: widget.minutes)]
            : steps,
        isPreview: preview,
      ),
    ));
  }

  void _operate(int index, _StepAction action) {
    setState(() {
      switch (action) {
        case _StepAction.up:
          _steps.insert(index - 1, _steps.removeAt(index));
        case _StepAction.down:
          _steps.insert(index + 1, _steps.removeAt(index));
        case _StepAction.delete:
          _steps.removeAt(index);
      }
    });
  }

  Widget _setup(TextTheme text, ColorScheme colors) {
    return MagicPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Icon(Icons.auto_awesome_outlined,
                      color: colors.onPrimaryContainer),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('On-device suggestions', style: text.labelLarge),
                    if (widget.title.trim().isNotEmpty)
                      Semantics(
                        header: true,
                        child: Text(widget.title, style: text.headlineSmall),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (widget.title.trim().isEmpty) ...[
            const SizedBox(height: 14),
            TextField(
              controller: _title,
              focusNode: _taskNameFocus,
              enabled: !_loading && !_saving && !_review,
              decoration: InputDecoration(
                  labelText: 'Task name', errorText: _inputError),
              onChanged: (_) {
                if (_inputError != null) setState(() => _inputError = null);
              },
            ),
          ],
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final tool in MagicTool.values)
                if (tool != MagicTool.breakdown || widget.allowBreakdown)
                  ChoiceChip(
                    label: Text(tool.label),
                    selected: _tool == tool,
                    showCheckmark: true,
                    onSelected: _saving ? null : (_) => _select(tool),
                  ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _settings(TextTheme text) {
    final contextLabel = switch (_tool) {
      MagicTool.tone => 'Wording to check (optional)',
      MagicTool.explain => 'What needs clarifying? (optional)',
      MagicTool.decide => 'Options, one per line',
      _ => null,
    };
    return MagicPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(_breakdown ? 'Detail level' : _tool.label,
                style: text.titleLarge),
          ),
          const SizedBox(height: 6),
          Text(switch (_tool) {
            MagicTool.breakdown => 'Choose how small to make each subtask.',
            MagicTool.rewrite =>
              'Turn the current task name into a clear action.',
            MagicTool.tone => 'See how your wording might come across.',
            MagicTool.explain => 'Clarify the goal and where to start.',
            MagicTool.decide => 'Compare your options and draft a next action.',
          }),
          if (_breakdown) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final detail in MagicDetail.values)
                  ChoiceChip(
                    label: Text(detail.label),
                    tooltip: '${detail.count} suggested subtasks',
                    selected: _detail == detail,
                    onSelected: _loading || _saving
                        ? null
                        : (_) => setState(() => _detail = detail),
                  ),
              ],
            ),
            Text('${_detail.count} suggested subtasks', style: text.bodySmall),
          ],
          if (contextLabel != null) ...[
            const SizedBox(height: 14),
            TextField(
              key: ValueKey(_tool),
              controller: _context,
              focusNode: _tool == MagicTool.decide ? _optionsFocus : null,
              enabled: !_loading && !_saving,
              minLines: _tool == MagicTool.decide ? 3 : 2,
              maxLines: 5,
              decoration: InputDecoration(
                labelText: contextLabel,
                errorText: _tool == MagicTool.decide &&
                        _inputError != 'Enter a task name to continue.'
                    ? _inputError
                    : null,
              ),
              onChanged: (_) {
                if (_inputError != null) setState(() => _inputError = null);
              },
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (_loading)
                OutlinedButton(
                    onPressed: _cancelRequest,
                    child: const Text('Cancel suggestion'))
              else
                FilledButton.tonalIcon(
                  onPressed: _saving ? null : _generate,
                  icon: Icon(
                      _review ? Icons.refresh : Icons.auto_awesome_outlined),
                  label: Text(_review ? 'Regenerate' : _tool.action),
                ),
              if (!_breakdown || !_review)
                OutlinedButton.icon(
                  onPressed: _saving ? null : _openFocus,
                  icon: const Icon(Icons.timer_outlined),
                  label: const Text('Focus'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _feedback(String message,
      {bool error = false, bool progress = false}) {
    final colors = Theme.of(context).colorScheme;
    return MagicPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (progress) ...[
            const LinearProgressIndicator(
                semanticsLabel: 'Generating suggestion'),
            const SizedBox(height: 12),
          ],
          Semantics(
            liveRegion: progress || error || _notice != null,
            child: Text(message,
                style:
                    TextStyle(color: error ? colors.error : colors.onSurface)),
          ),
          if (error && !_review) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _generate,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry suggestion'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _textPreview(TextTheme text) => MagicPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
                header: true,
                child: Text('Suggestion preview', style: text.titleLarge)),
            const SizedBox(height: 8),
            Text(
              _tool == MagicTool.rewrite
                  ? 'Edit the suggested title before replacing your task name.'
                  : 'Edit the suggestion before adding it to your task notes.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _result,
              enabled: !_saving,
              minLines: _tool == MagicTool.rewrite ? 1 : 5,
              maxLines: 12,
              decoration: InputDecoration(
                labelText: _tool == MagicTool.rewrite
                    ? 'Suggested title'
                    : 'Suggested note',
                alignLabelWithHint: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      );

  Widget _planHeading(TextTheme text) => MagicPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              liveRegion: true,
              child: Text('Suggested subtasks', style: text.titleLarge),
            ),
            const SizedBox(height: 6),
            Text(
              '${_steps.length} ${_steps.length == 1 ? 'subtask' : 'subtasks'} · ${_generatedDetail!.label} detail',
              style: text.labelLarge,
            ),
            const SizedBox(height: 6),
            const Text(
                'Open a subtask to edit it. Use its actions to move or delete it.'),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _validSteps && !_saving ? _openFocus : null,
              icon: const Icon(Icons.timer_outlined),
              label: const Text('Focus on preview'),
            ),
          ],
        ),
      );

  Widget _estimate(TextTheme text, ColorScheme colors) {
    final likely = _validSteps
        ? _steps.fold<int>(0, (sum, step) => sum + int.parse(step.minutes))
        : 0;
    return MagicPanel(
      highlight: true,
      child: DefaultTextStyle.merge(
        style: TextStyle(color: colors.onPrimaryContainer),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                'Time estimate',
                style: text.titleMedium
                    ?.copyWith(color: colors.onPrimaryContainer),
              ),
            ),
            const SizedBox(height: 6),
            if (likely == 0)
              Text(_steps.isEmpty
                  ? 'Add subtasks for an estimate.'
                  : 'Enter a valid duration and name for each subtask.')
            else ...[
              const Text(
                  'Likely adds up your subtasks. Low and high allow for variation.'),
              const SizedBox(height: 12),
              Wrap(
                spacing: 20,
                runSpacing: 12,
                children: [
                  _estimateValue('Low',
                      (likely * 0.75).round().clamp(1, likely), text, colors),
                  _estimateValue('Likely', likely, text, colors),
                  _estimateValue('High', (likely * 1.5).ceil(), text, colors),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _estimateValue(
          String label, int value, TextTheme text, ColorScheme colors) =>
      Semantics(
        label: '$label estimate, $value minutes',
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label),
              Text(
                '$value min',
                style: text.titleMedium?.copyWith(
                  color: colors.onPrimaryContainer,
                  fontWeight:
                      label == 'Likely' ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );

  Widget _stepList() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_steps.isEmpty)
            _feedback('No subtasks in this preview. Add one or regenerate.'),
          for (var i = 0; i < _steps.length; i++)
            Padding(
              key: ValueKey(_steps[i].source.id),
              padding: const EdgeInsets.only(bottom: 8),
              child: _SubtaskCard(
                step: _steps[i],
                index: i,
                count: _steps.length,
                enabled: !_saving,
                onEdit: () => setState(() {}),
                onAction: (action) => _operate(i, action),
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Material(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(8),
              child: OutlinedButton.icon(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                          _steps.add(
                              _StepDraft(TaskStep(name: ''))..expanded = true);
                        }),
                icon: const Icon(Icons.add),
                label: const Text('Add subtask'),
              ),
            ),
          ),
        ],
      );

  Widget _reviewPlan(bool wide, TextTheme text, ColorScheme colors) {
    final estimate = _estimate(text, colors);
    final list = _stepList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _planHeading(text),
        const SizedBox(height: 12),
        if (wide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 2, child: list),
              const SizedBox(width: 16),
              SizedBox(width: 286, child: estimate),
            ],
          )
        else ...[
          estimate,
          const SizedBox(height: 12),
          list,
        ],
      ],
    );
  }

  Widget _footer() {
    final target = widget.onApply == null
        ? 'your task draft'
        : widget.recurring
            ? 'this routine series'
            : 'this task';
    final detail = _breakdown
        ? 'Adds ${_steps.length} ${_steps.length == 1 ? 'subtask' : 'subtasks'} to $target.'
        : _tool == MagicTool.rewrite
            ? 'Replaces the title of $target.'
            : 'Adds a note to $target.';
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      runSpacing: 6,
      children: [
        Text(detail),
        FilledButton.icon(
          onPressed: _canApply ? _apply : null,
          icon: const Icon(Icons.check),
          label: Text(_saving
              ? 'Applying…'
              : widget.onApply == null
                  ? 'Apply to draft'
                  : 'Apply to task'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    return PopScope<MagicTodoChange>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _back},
        child: Focus(
          focusNode: _keyboardFocus,
          autofocus: true,
          skipTraversal: true,
          includeSemantics: false,
          child: MagicTodoScaffold(
            title: 'Magic Todo',
            onBack: _back,
            footer: _review && !keyboard ? _footer() : null,
            body: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 800 &&
                    MediaQuery.textScalerOf(context).scale(16) < 23;
                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1020),
                        child: FocusTraversalGroup(
                          policy: ReadingOrderTraversalPolicy(),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _setup(text, colors),
                              const SizedBox(height: 12),
                              _settings(text),
                              const SizedBox(height: 12),
                              if (_loading)
                                _feedback('Creating your suggestion…',
                                    progress: true),
                              if (_notice case final notice?) _feedback(notice),
                              if (_error case final error?)
                                _feedback(error, error: true),
                              if (_review)
                                AnimatedSwitcher(
                                  duration:
                                      MediaQuery.disableAnimationsOf(context)
                                          ? Duration.zero
                                          : const Duration(milliseconds: 180),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      SizedBox(key: _previewAnchor),
                                      if (_breakdown)
                                        _reviewPlan(wide, text, colors)
                                      else
                                        _textPreview(text),
                                    ],
                                  ),
                                ),
                              if (!_loading &&
                                  !_review &&
                                  _error == null &&
                                  _notice == null)
                                _feedback(
                                    'Your suggestion will appear here for review.'),
                              if (_review && keyboard) ...[
                                const SizedBox(height: 12),
                                MagicPanel(child: _footer()),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

enum _StepAction { up, down, delete }

class _StepDraft {
  _StepDraft(this.source)
      : name = source.name,
        description = source.description,
        minutes = source.minutes.toString();

  final TaskStep source;
  String name;
  String description;
  String minutes;
  bool expanded = false;
  bool get validMinutes =>
      (int.tryParse(minutes) ?? 0) >= 1 && (int.tryParse(minutes) ?? 0) <= 1440;
  bool get valid => name.trim().isNotEmpty && validMinutes;

  TaskStep toStep() => source.copyWith(
        name: name.trim(),
        description: description.trim(),
        minutes: int.parse(minutes),
      );
}

class _SubtaskCard extends StatelessWidget {
  const _SubtaskCard({
    required this.step,
    required this.index,
    required this.count,
    required this.enabled,
    required this.onEdit,
    required this.onAction,
  });

  final _StepDraft step;
  final int index;
  final int count;
  final bool enabled;
  final VoidCallback onEdit;
  final ValueChanged<_StepAction> onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = step.name.trim().isEmpty ? 'Untitled subtask' : step.name;
    return MagicPanel(
      padding: 0,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  expanded: step.expanded,
                  child: InkWell(
                    onTap: enabled
                        ? () {
                            step.expanded = !step.expanded;
                            onEdit();
                          }
                        : null,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 52),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 8, 0, 8),
                        child: Row(
                          children: [
                            Icon(step.expanded
                                ? Icons.expand_less
                                : Icons.expand_more),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(label,
                                      style: theme.textTheme.titleSmall),
                                  Text(
                                    step.validMinutes
                                        ? '${step.minutes} min'
                                        : 'Duration required',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              PopupMenuButton<_StepAction>(
                enabled: enabled,
                tooltip: 'Actions for subtask ${index + 1}, $label',
                onSelected: onAction,
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: _StepAction.up,
                    enabled: index > 0,
                    child: const Text('Move up'),
                  ),
                  PopupMenuItem(
                    value: _StepAction.down,
                    enabled: index < count - 1,
                    child: const Text('Move down'),
                  ),
                  const PopupMenuItem(
                      value: _StepAction.delete, child: Text('Delete subtask')),
                ],
              ),
            ],
          ),
          if (step.expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
              child: Column(
                children: [
                  TextFormField(
                    initialValue: step.name,
                    enabled: enabled,
                    autofocus: step.name.isEmpty,
                    textInputAction: TextInputAction.next,
                    decoration:
                        const InputDecoration(labelText: 'Subtask name'),
                    onChanged: (value) {
                      step.name = value;
                      onEdit();
                    },
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    initialValue: step.description,
                    enabled: enabled,
                    minLines: 1,
                    maxLines: 4,
                    decoration:
                        const InputDecoration(labelText: 'Notes (optional)'),
                    onChanged: (value) => step.description = value,
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    initialValue: step.minutes,
                    enabled: enabled,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: InputDecoration(
                      labelText: 'Duration in minutes',
                      errorText:
                          step.validMinutes ? null : 'Enter 1–1440 minutes.',
                    ),
                    onChanged: (value) {
                      step.minutes = value;
                      onEdit();
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
