import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/task_step.dart';
import '../../models/task_estimate.dart';
import '../../utils/task_time_utils.dart';
import 'magic_estimate_editor.dart';
import '../../services/magic_todo.dart';
import '../../services/hive_service.dart';
import '../../services/magic_local_model.dart';
import '../../services/magic_model_tools.dart';
import '../../services/local_recovery.dart';
import 'magic_dictation_dialog.dart';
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
  bool standalone = false,
  TaskEstimate? savedEstimate,
  TaskStep? breakdownTarget,
  ({HiveService storage, String scope})? recoverDraft,
  Future<void> Function()? onFocus,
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
        standalone: standalone,
        savedEstimate: savedEstimate,
        breakdownTarget: breakdownTarget,
        recoverDraft: recoverDraft,
        onFocus: onFocus,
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
    this.standalone = false,
    this.savedEstimate,
    this.breakdownTarget,
    this.recoverDraft,
    this.onFocus,
    this.onApply,
    this.generate,
    this.startModel,
  });

  final String title;
  final String notes;
  final List<TaskStep> savedSteps;
  final int minutes;
  final bool allowBreakdown;
  final bool recurring;
  final bool standalone;
  final TaskEstimate? savedEstimate;
  final TaskStep? breakdownTarget;
  final ({HiveService storage, String scope})? recoverDraft;
  final Future<void> Function()? onFocus;
  final Future<void> Function(MagicTodoChange change)? onApply;
  final Future<MagicSuggestion> Function(MagicRequest)? generate;
  final LocalMagicGeneration Function(String prompt, String grammar)?
      startModel;

  @override
  State<MagicTodoScreen> createState() => _MagicTodoScreenState();
}

class _MagicTodoScreenState extends State<MagicTodoScreen>
    with WidgetsBindingObserver {
  late final _title = TextEditingController(text: widget.title);
  final _context = TextEditingController();
  final _background = TextEditingController();
  final _result = TextEditingController();
  final _toolInputs = <MagicTool, (String, String)>{};
  Timer? _draftDebounce;
  final _keyboardFocus = FocusNode(debugLabel: 'Magic Todo shortcuts');
  final _taskNameFocus = FocusNode(debugLabel: 'Magic Todo task name');
  final _optionsFocus = FocusNode(debugLabel: 'Magic Todo decision options');
  final _previewAnchor = GlobalKey();
  late MagicTool _tool = widget.standalone
      ? MagicTool.rewrite
      : widget.allowBreakdown
          ? MagicTool.breakdown
          : MagicTool.estimate;
  bool _useModel = false;
  bool _importing = false;
  bool _includeReply = false;
  bool _replaceTitle = false;
  static const _tones = [
    'Professional',
    'Friendly',
    'Direct',
    'Diplomatic',
    'Concise'
  ];
  final _selectedTones = <String>{'Professional'};
  final _rewrites = <String, String>{};
  final _rejectedRewrites = <String>{};
  String? _selectedRewrite;
  int _strength = 2;
  String _simplicity = 'Beginner';
  String _original = '';
  LocalMagicGeneration? _generation;

  MagicDetail _detail = MagicDetail.balanced;
  MagicDetail? _generatedDetail;
  TaskEstimate? _estimateDraft;
  bool _estimateEdited = false;
  final List<_StepDraft> _steps = [];
  String? _inputError;
  String? _error;
  String? _notice;
  int _request = 0;
  bool _review = false;
  bool _loading = false;
  bool _saving = false;
  bool _saveSlow = false;
  Timer? _saveDeadline;
  bool _confirming = false;
  bool _openingChild = false;
  bool _retrySuggestion = false;
  bool _stale = false;

  bool get _breakdown => _tool == MagicTool.breakdown;
  bool get _estimating => _tool == MagicTool.estimate;
  int get _nodeLimit => magicRemainingSteps(widget.savedSteps.length);
  int get _initialDepth => widget.breakdownTarget == null
      ? 0
      : (taskStepTree(widget.savedSteps)
                  .where((node) => node.step.id == widget.breakdownTarget!.id)
                  .firstOrNull
                  ?.depth ??
              0) +
          1;

  List<TaskStep> _previewSteps() =>
      taskStepTree(_steps.map((step) => step.toStep()).toList())
          .map((node) => node.step)
          .toList();

  bool get _validSteps =>
      _steps.isNotEmpty &&
      _steps.length <= _nodeLimit &&
      _steps.every((step) => step.valid);
  bool get _canApply =>
      !_loading &&
      !_saving &&
      !_stale &&
      !widget.standalone &&
      (_estimating
          ? _estimateDraft != null
          : _review &&
              (_breakdown ? _validSteps : _result.text.trim().isNotEmpty));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.recoverDraft case final recovery?) {
      try {
        final draft = recovery.storage.magicInputDraft(recovery.scope);
        final tool = MagicTool.values
            .where((value) => value.name == draft?.tool)
            .firstOrNull;
        if (draft != null &&
            tool != null &&
            (widget.allowBreakdown || tool != MagicTool.breakdown)) {
          _tool = tool;
          if (widget.title.trim().isEmpty) _title.text = draft.title;
          _context.text = draft.input;
          _background.text = draft.background;
          _notice =
              'Your unsaved input was recovered. Review it before generating or applying.';
        }
      } catch (_) {
        _notice =
            'The previous draft could not be read. You can continue editing.';
      }
      _title.addListener(_queueDraftSave);
      _context.addListener(_queueDraftSave);
      _background.addListener(_queueDraftSave);
    }
  }

  void _queueDraftSave() {
    if (_saving || _confirming) return;
    _draftDebounce?.cancel();
    _draftDebounce = Timer(const Duration(milliseconds: 500), _checkpointInput);
  }

  Future<void> _checkpointInput() async {
    final recovery = widget.recoverDraft;
    if (recovery == null || !mounted) return;
    try {
      if (_title.text == widget.title &&
          _context.text.trim().isEmpty &&
          _background.text.trim().isEmpty) {
        await recovery.storage.clearMagicInputDraft(recovery.scope);
      } else {
        await recovery.storage.saveMagicInputDraft(
          recovery.scope,
          tool: _tool.name,
          title: _title.text,
          input: _context.text,
          background: _background.text,
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _notice = localWriteMessage(error,
            'Your input is open here. Momentum could not save it for recovery after closing.'));
      }
    }
  }

  Future<void> _clearInputCheckpoint() async {
    _draftDebounce?.cancel();
    if (widget.recoverDraft case final recovery?) {
      try {
        await recovery.storage
            .clearMagicInputDraft(recovery.scope)
            .timeout(const Duration(seconds: 5));
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'A copy of your draft may reappear. Check local storage and discard it again if needed.'),
          ));
        }
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (_loading) {
        _cancelRequest(
            'Suggestion paused when Momentum left the foreground. Your input is still here. Generate again when ready.');
      }
      if (_draftDebounce?.isActive == true) {
        _draftDebounce!.cancel();
        unawaited(_checkpointInput());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _draftDebounce?.cancel();
    _saveDeadline?.cancel();
    _title.dispose();
    _generation?.cancel();
    _context.dispose();
    _background.dispose();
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
    if (_saving || _confirming || _importing || _openingChild) return;
    if (_review ||
        _estimateEdited ||
        _context.text.trim().isNotEmpty ||
        _background.text.trim().isNotEmpty ||
        _toolInputs.values
            .any((input) => input.$1.isNotEmpty || input.$2.isNotEmpty) ||
        _title.text.trim() != widget.title.trim()) {
      if (!await _confirmDiscard()) return;
    }
    if (mounted) {
      _generation?.cancel();
      _generation = null;
      _request++;
      _confirming = true;
      try {
        await _clearInputCheckpoint();
        if (mounted) Navigator.pop(context);
      } finally {
        _confirming = false;
      }
    }
  }

  Future<void> _select(MagicTool tool) async {
    if (_tool == tool ||
        _saving ||
        _confirming ||
        _importing ||
        _openingChild ||
        _stale) {
      return;
    }
    if ((_review || _estimateEdited) && !await _confirmDiscard()) return;
    if (!mounted) return;
    _generation?.cancel();
    _generation = null;
    setState(() {
      _toolInputs[_tool] = (_context.text, _background.text);
      _request++;
      _loading = false;
      _tool = tool;
      _steps.clear();
      _estimateDraft = null;
      _estimateEdited = false;
      final input = _toolInputs[tool];
      _context.text =
          input?.$1 ?? (tool == MagicTool.rewrite ? widget.title : '');
      _background.text = input?.$2 ?? '';
      _replaceTitle = false;
      _result.clear();
      _rewrites.clear();
      _rejectedRewrites.clear();
      _selectedRewrite = null;
      _review = false;
      _error = null;
      _retrySuggestion = false;
      _notice = null;
      _inputError = null;
    });
  }

  Future<void> _generate() async {
    if (_loading ||
        _saving ||
        _confirming ||
        _importing ||
        _openingChild ||
        _stale) {
      return;
    }
    final title = widget.breakdownTarget?.name ?? _title.text.trim();
    final extra = _context.text.trim();
    final toolsSettings = MagicToolSettings(
      includeReply: _includeReply,
      simplicity: _simplicity,
      background: _background.text.trim(),
    );
    final tones = _selectedTones.toList(growable: false);
    final strength = _strength;
    final options = magicOptions(extra);
    final issue = switch (_tool) {
      MagicTool.estimate => 'Use the planning range editor for Estimate.',
      MagicTool.breakdown when title.isEmpty =>
        'Enter a task name to continue.',
      MagicTool.decide when options.length < 2 =>
        'Enter at least two different options, one per line.',
      MagicTool.decide
          when options.length > 6 ||
              options.any((option) => option.length > 180) =>
        'Use up to six options of 180 characters each.',
      MagicTool.rewrite ||
      MagicTool.tone ||
      MagicTool.explain when extra.isEmpty =>
        'Enter text to continue.',
      _ => null,
    };
    if (issue != null) {
      setState(() => _inputError = issue);
      (title.isEmpty && _breakdown ? _taskNameFocus : _optionsFocus)
          .requestFocus();
      return;
    }
    if (_review &&
        (_tool != MagicTool.rewrite ||
            _rewrites.length > _rejectedRewrites.length) &&
        !await _confirmDiscard()) {
      return;
    }
    if (!mounted) return;
    _keyboardFocus.requestFocus();
    final request = ++_request;
    setState(() {
      _loading = true;
      _inputError = null;
      _error = null;
      _retrySuggestion = false;
      _notice = null;
    });
    try {
      final input = (
        title: title,
        notes: widget.breakdownTarget?.description ?? widget.notes,
        context: extra,
        detail: _detail,
        tool: _tool,
      );
      final rewrites = <String, String>{};
      var suggestion = (text: '', steps: const <TaskStep>[]);
      if (input.tool == MagicTool.rewrite) {
        // The native runtime supports one generation at a time. Validate each
        // tone before publishing the comparison, and stop when it is cancelled.
        for (final tone in tones) {
          final previous = extra == _original ? _rewrites[tone] ?? '' : '';
          final alternative = await _suggest(
              input,
              MagicToolSettings(
                tone: tone,
                strength: strength,
                previousRewrite: String.fromCharCodes(previous.runes.take(240)),
              ));
          if (!mounted || request != _request) return;
          rewrites[tone] = alternative.text;
        }
      } else {
        suggestion = await _suggest(input, toolsSettings);
      }
      if (!mounted || request != _request) return;
      setState(() {
        _steps
          ..clear()
          ..addAll(suggestion.steps.take(_nodeLimit).map(_StepDraft.new));
        _rewrites
          ..clear()
          ..addAll(rewrites);
        _rejectedRewrites.clear();
        _selectedRewrite = rewrites.length == 1 ? rewrites.keys.single : null;
        _result.text = _selectedRewrite == null
            ? suggestion.text
            : rewrites[_selectedRewrite]!;
        _replaceTitle = false;
        _original = extra;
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
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        _retrySuggestion = error is! MagicModelException || error.canRetry;
        _error = switch (error) {
          MagicModelException() => error.message,
          TimeoutException() =>
            'The suggestion timed out. Your input is still here. Try again.',
          _ => 'Could not create a suggestion. Your input is still here.',
        };
      });
    }
  }

  Future<MagicSuggestion> _suggest(
      MagicRequest input, MagicToolSettings settings) async {
    final MagicSuggestion suggestion;
    if (widget.generate case final generate?) {
      suggestion = await generate(input).timeout(const Duration(seconds: 15));
    } else if (input.tool == MagicTool.breakdown && !_useModel) {
      suggestion = await generateMagicSuggestion(input)
          .timeout(const Duration(seconds: 15));
    } else {
      final prompt = magicModelPrompt(input, settings);
      final grammar = magicModelGrammar(input, settings);
      final generation = widget.startModel?.call(prompt, grammar) ??
          MagicLocalModel.instance.start(prompt, grammar: grammar);
      _generation = generation;
      try {
        suggestion =
            readMagicModelResult(await generation.result, input, settings);
      } finally {
        if (identical(_generation, generation)) _generation = null;
      }
    }
    if (input.tool == MagicTool.breakdown
        ? suggestion.steps.isEmpty
        : suggestion.text.trim().isEmpty) {
      throw const MagicModelException(
          'The suggestion was empty. Try again with clearer input.');
    }
    return suggestion;
  }

  void _chooseRewrite(String tone) {
    setState(() {
      _selectedRewrite = tone;
      _result.text = _rewrites[tone]!;
    });
  }

  void _rejectRewrite(String tone) {
    setState(() {
      if (tone == _selectedRewrite) {
        _selectedRewrite = null;
        _result.clear();
        _replaceTitle = false;
      }
      _rejectedRewrites.add(tone);
    });
  }

  void _cancelRequest([String message = 'Suggestion cancelled.']) {
    if (!_loading) return;
    _generation?.cancel();
    _generation = null;
    setState(() {
      _request++;
      _loading = false;
      _notice = message;
    });
  }

  Future<void> _apply() async {
    if (!_canApply || _confirming) return;
    final edit = _result.text.trim();
    final title = _title.text.trim();
    if (title.isEmpty && _breakdown) {
      setState(() => _inputError = 'Enter a task name to continue.');
      _taskNameFocus.requestFocus();
      return;
    }
    final change = MagicTodoChange(
      title: _tool == MagicTool.rewrite && _replaceTitle
          ? edit
          : widget.title.trim().isEmpty && title.isNotEmpty
              ? title
              : null,
      note: _breakdown ||
              _estimating ||
              (_tool == MagicTool.rewrite && _replaceTitle)
          ? null
          : edit,
      estimate: _estimating ? _estimateDraft : null,
      steps: _breakdown
          ? [
              for (final step in _previewSteps())
                step.parentId == null && widget.breakdownTarget != null
                    ? step.copyWith(parentId: widget.breakdownTarget!.id)
                    : step,
            ]
          : const [],
    );
    _keyboardFocus.requestFocus();
    setState(() {
      _saving = true;
      _saveSlow = false;
      _error = null;
      _retrySuggestion = false;
    });
    _saveDeadline = Timer(const Duration(seconds: 10), () {
      setState(() {
        _saveSlow = true;
        _notice =
            'Momentum is still checking whether the task was saved. Your preview is open.';
      });
    });
    try {
      await widget.onApply?.call(change);
      await _clearInputCheckpoint();
      if (mounted) Navigator.pop(context, change);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveSlow = false;
        _notice = null;
        _stale = error is MagicApplyConflict || error is StaleTaskReference;
        _error = _stale
            ? 'The task was removed or changed. Copy your preview if needed, then reopen Magic Todo from the latest task.'
            : localWriteMessage(error,
                'Could not apply your changes. Your preview is still here. Try Apply again.');
      });
    } finally {
      _saveDeadline?.cancel();
    }
  }

  Future<void> _openFocus() async {
    if (_openingChild || _loading || _saving || _confirming || _importing) {
      return;
    }
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _inputError = 'Enter a task name to continue.');
      _taskNameFocus.requestFocus();
      return;
    }
    final preview = _breakdown && _review && _validSteps;
    final openFocus = widget.onFocus;
    _openingChild = true;
    try {
      if (!preview && openFocus != null) {
        await openFocus();
        return;
      }
      final steps = preview
          ? taskLeafSteps(_previewSteps())
          : widget.savedSteps
              .where((step) => !step.isCompleted && !step.isCancelled)
              .toList();
      _keyboardFocus.requestFocus();
      await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => MagicFocusScreen(
          title: title,
          steps: steps.isEmpty
              ? [TaskStep(name: title, minutes: widget.minutes)]
              : steps,
          isPreview: true,
        ),
      ));
    } finally {
      _openingChild = false;
    }
  }

  void _operate(_StepDraft step, _StepAction action) {
    final siblings = _steps
        .where((item) => item.source.parentId == step.source.parentId)
        .toList();
    final index = siblings.indexOf(step);
    setState(() {
      switch (action) {
        case _StepAction.up:
        case _StepAction.down:
          final neighbor =
              siblings[index + (action == _StepAction.up ? -1 : 1)];
          final from = _steps.indexOf(step);
          final to = _steps.indexOf(neighbor);
          _steps[from] = neighbor;
          _steps[to] = step;
        case _StepAction.child:
          _steps.add(_StepDraft(TaskStep(name: '', parentId: step.source.id))
            ..expanded = true);
        case _StepAction.delete:
          final removed = <String>{step.source.id};
          // At most three levels. Remove the entire subtree.
          for (var depth = 0; depth < 3; depth++) {
            removed.addAll(_steps
                .where((item) => removed.contains(item.source.parentId))
                .map((item) => item.source.id)
                .toList());
          }
          _steps.removeWhere((item) => removed.contains(item.source.id));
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
                    Text('Magic Todo', style: text.labelLarge),
                    if (widget.title.trim().isNotEmpty)
                      Semantics(
                        header: true,
                        child: Text(
                            widget.breakdownTarget?.name ?? widget.title,
                            style: text.headlineSmall),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (!widget.standalone && widget.title.trim().isEmpty) ...[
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
                if ((widget.breakdownTarget == null ||
                        tool == MagicTool.breakdown) &&
                    (tool != MagicTool.breakdown || widget.allowBreakdown) &&
                    (!widget.standalone || tool != MagicTool.estimate))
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

  Future<void> _importModel() async {
    if (_importing || _loading || _saving || _openingChild || _confirming) {
      return;
    }
    setState(() {
      _importing = true;
      _error = null;
      _retrySuggestion = false;
      _notice = null;
    });
    try {
      final imported = await MagicLocalModel.instance.importModel();
      if (mounted) {
        setState(() => _notice =
            imported ? 'Local model is ready.' : 'Model import cancelled.');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error is MagicModelException
            ? error.message
            : 'Could not import the model. Try again.');
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _dictate() async {
    if (_openingChild || _loading || _saving || _importing || _confirming) {
      return;
    }
    _openingChild = true;
    final String? result;
    try {
      result = await showMagicDictation(context);
    } finally {
      _openingChild = false;
    }
    final transcript = result?.trim();
    if (!mounted || transcript == null || transcript.isEmpty) return;
    setState(() {
      _context.text = [_context.text.trim(), transcript]
          .where((part) => part.isNotEmpty)
          .join(_tool == MagicTool.decide ? '\n' : ' ');
      _inputError = null;
    });
  }

  Widget _settings(TextTheme text) {
    final contextLabel = switch (_tool) {
      MagicTool.rewrite => 'Text to rewrite',
      MagicTool.tone => 'Message to check',
      MagicTool.explain => 'Topic to explain',
      MagicTool.decide => 'Options, one per line',
      _ => null,
    };
    final editEnabled = !_loading && !_saving && !_importing;
    final usesModel = !_breakdown || _useModel;
    final modelUnavailableOnWeb =
        kIsWeb && usesModel && widget.startModel == null;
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
            MagicTool.estimate => 'Plan a range for this task.',
            MagicTool.rewrite =>
              'Choose up to three tones and how strongly to change the wording.',
            MagicTool.tone => 'See how your wording might come across.',
            MagicTool.explain =>
              'Get an explanation, an example and key terms.',
            MagicTool.decide =>
              'Compare options against the constraints you provide.',
          }),
          if (modelUnavailableOnWeb) ...[
            const SizedBox(height: 6),
            Text(MagicLocalModel.noRuntime.message),
          ],
          if (_breakdown) ...[
            if (kIsWeb)
              const Text('Use rule-based starting points.')
            else
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Use local language model'),
                subtitle: Text(_useModel
                    ? 'Generate task-specific steps.'
                    : 'Use rule-based starting points.'),
                value: _useModel,
                onChanged: editEnabled
                    ? (value) => setState(() => _useModel = value)
                    : null,
              ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final detail in MagicDetail.values)
                  ChoiceChip(
                    label: Text(detail.label),
                    tooltip: '${detail.count} suggested subtasks',
                    selected: _detail == detail,
                    onSelected: editEnabled
                        ? (_) => setState(() => _detail = detail)
                        : null,
                  ),
              ],
            ),
            Text('${_detail.count} suggested subtasks', style: text.bodySmall),
            if (_nodeLimit == 0)
              const Text('This checklist has room for up to 50 steps.'),
          ],
          if (contextLabel != null) ...[
            const SizedBox(height: 14),
            TextField(
              key: ValueKey(_tool),
              controller: _context,
              focusNode: _optionsFocus,
              enabled: editEnabled,
              maxLength: 3000,
              minLines: _tool == MagicTool.decide ? 3 : 2,
              maxLines: 5,
              decoration: InputDecoration(
                  labelText: contextLabel, errorText: _inputError),
              onChanged: (_) {
                if (_inputError != null) setState(() => _inputError = null);
              },
            ),
            if (!kIsWeb)
              TextButton.icon(
                onPressed: editEnabled ? _dictate : null,
                icon: const Icon(Icons.mic_none),
                label: const Text('Dictate input'),
              ),
          ],
          if (_tool == MagicTool.rewrite) ...[
            const SizedBox(height: 8),
            Text('Rewrite tones', style: text.titleSmall),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final tone in _tones)
                  FilterChip(
                    label: Text(tone),
                    selected: _selectedTones.contains(tone),
                    onSelected: editEnabled &&
                            (_selectedTones.contains(tone)
                                ? _selectedTones.length > 1
                                : _selectedTones.length < 3)
                        ? (selected) => setState(() {
                              if (selected) {
                                _selectedTones.add(tone);
                              } else {
                                _selectedTones.remove(tone);
                              }
                            })
                        : null,
                  ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              initialValue: _strength,
              decoration: const InputDecoration(labelText: 'Rewrite strength'),
              items: const [
                DropdownMenuItem(value: 1, child: Text('Light')),
                DropdownMenuItem(value: 2, child: Text('Medium')),
                DropdownMenuItem(value: 3, child: Text('Strong')),
              ],
              onChanged: editEnabled
                  ? (value) => setState(() => _strength = value!)
                  : null,
            ),
          ],
          if (_tool == MagicTool.tone)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Include a draft reply'),
              value: _includeReply,
              onChanged: editEnabled
                  ? (value) => setState(() => _includeReply = value)
                  : null,
            ),
          if (_tool == MagicTool.explain)
            DropdownButtonFormField<String>(
              initialValue: _simplicity,
              decoration: const InputDecoration(labelText: 'Explanation level'),
              items: [
                for (final level in ['Very simple', 'Beginner', 'Intermediate'])
                  DropdownMenuItem(value: level, child: Text(level)),
              ],
              onChanged: editEnabled
                  ? (value) => setState(() => _simplicity = value!)
                  : null,
            ),
          if (_tool == MagicTool.tone ||
              _tool == MagicTool.explain ||
              _tool == MagicTool.decide)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: TextField(
                key: ValueKey('background-$_tool'),
                controller: _background,
                enabled: editEnabled,
                minLines: 2,
                maxLines: 4,
                maxLength: 1200,
                decoration: InputDecoration(
                    labelText: switch (_tool) {
                  MagicTool.tone => 'Situation or relationship (optional)',
                  MagicTool.explain => 'What you already know (optional)',
                  _ => 'Constraints and priorities',
                }),
              ),
            ),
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
                  onPressed: !editEnabled ||
                          _stale ||
                          modelUnavailableOnWeb ||
                          (_breakdown && _nodeLimit == 0)
                      ? null
                      : _generate,
                  icon: Icon(
                      _review ? Icons.refresh : Icons.auto_awesome_outlined),
                  label: Text(_review
                      ? 'Regenerate'
                      : _tool == MagicTool.rewrite && _selectedTones.length > 1
                          ? 'Compare rewrites'
                          : _tool.action),
                ),
              if (usesModel && !modelUnavailableOnWeb)
                OutlinedButton.icon(
                  onPressed: editEnabled ? _importModel : null,
                  icon: const Icon(Icons.folder_open),
                  label: Text(
                      _importing ? 'Verifying model?' : 'Import local model'),
                ),
              if (!widget.standalone &&
                  (widget.onApply == null || widget.onFocus != null) &&
                  widget.breakdownTarget == null &&
                  (!_breakdown || !_review))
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
          if (error && _retrySuggestion && !_loading && !_importing) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _generate,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry suggestion'),
            ),
          ],
          if (error && _stale && _review)
            TextButton.icon(
              onPressed: () => _copyResult(_breakdown
                  ? _steps
                      .map((step) => [step.name, step.description]
                          .where((part) => part.isNotEmpty)
                          .join('\n'))
                      .join('\n\n')
                  : _result.text.trim()),
              icon: const Icon(Icons.copy),
              label: const Text('Copy preview'),
            ),
        ],
      ),
    );
  }

  Future<void> _copyResult(String value) async {
    final messenger = ScaffoldMessenger.of(context);
    var message = 'Result copied.';
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      message = 'Could not copy the result. Your preview is still open.';
    }
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Widget _textPreview(TextTheme text) => MagicPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
                header: true,
                child: Text('Suggestion preview', style: text.titleLarge)),
            const SizedBox(height: 8),
            const Text('Review and edit before copying or applying.'),
            const SizedBox(height: 12),
            if (_tool == MagicTool.rewrite)
              _rewritePreview(text)
            else
              _resultEditor(),
          ],
        ),
      );

  Widget _rewritePreview(TextTheme text) {
    final original = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Original', style: text.titleSmall),
        SelectableText(_original),
      ],
    );
    final alternatives = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final entry in _rewrites.entries)
          if (!_rejectedRewrites.contains(entry.key))
            _rewriteOption(entry.key, entry.value, text),
        if (_rewrites.length == _rejectedRewrites.length)
          const Text(
              'All alternatives were rejected. Regenerate to try again.'),
      ],
    );
    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth >= 700 &&
          MediaQuery.textScalerOf(context).scale(16) < 23) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: original),
            const SizedBox(width: 24),
            Expanded(child: alternatives),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [original, alternatives],
      );
    });
  }

  Widget _resultEditor() {
    final rewrite = _tool == MagicTool.rewrite;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _result,
          enabled: !_saving && !_loading,
          minLines: rewrite ? 1 : 5,
          maxLines: 12,
          maxLength: 10000,
          decoration: InputDecoration(
            labelText: rewrite ? 'Suggested rewrite' : 'Suggested note',
            alignLabelWithHint: true,
          ),
          onChanged: (value) => setState(() {
            if (_selectedRewrite case final tone?) _rewrites[tone] = value;
          }),
        ),
        if (rewrite && !widget.standalone)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Replace task name'),
            value: _replaceTitle,
            onChanged: _saving || _loading
                ? null
                : (value) => setState(() => _replaceTitle = value == true),
          ),
        TextButton.icon(
          onPressed: _result.text.trim().isEmpty
              ? null
              : () => _copyResult(_result.text.trim()),
          icon: const Icon(Icons.copy),
          label: const Text('Copy result'),
        ),
      ],
    );
  }

  Widget _rewriteOption(String tone, String value, TextTheme text) {
    final selected = _selectedRewrite == tone;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(selected ? '$tone · Selected' : tone, style: text.titleSmall),
          if (selected) _resultEditor() else SelectableText(value),
          Wrap(
            spacing: 8,
            children: [
              if (!selected)
                OutlinedButton(
                  onPressed:
                      _loading || _saving ? null : () => _chooseRewrite(tone),
                  child: Text('Use $tone'),
                ),
              TextButton(
                onPressed:
                    _loading || _saving ? null : () => _rejectRewrite(tone),
                child: Text('Reject $tone'),
              ),
            ],
          ),
        ],
      ),
    );
  }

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
        ? taskLeafSteps(_previewSteps())
            .fold<int>(0, (sum, step) => sum + step.minutes)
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

  Widget _stepList() {
    final byId = {for (final draft in _steps) draft.source.id: draft};
    final tree = taskStepTree(_steps.map((step) => step.source).toList());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_steps.isEmpty)
          _feedback('No subtasks in this preview. Add one or regenerate.'),
        for (final (index, node) in tree.indexed)
          Padding(
            key: ValueKey(node.step.id),
            padding:
                EdgeInsetsDirectional.only(bottom: 8, start: 14.0 * node.depth),
            child: _SubtaskCard(
              step: byId[node.step.id]!,
              index: index,
              canMoveUp: tree
                  .take(index)
                  .any((item) => item.step.parentId == node.step.parentId),
              canMoveDown: tree
                  .skip(index + 1)
                  .any((item) => item.step.parentId == node.step.parentId),
              canAddChild: canBreakDownMagicStep(
                depth: node.depth + _initialDepth,
                stepCount: widget.savedSteps.length + _steps.length,
              ),
              enabled: !_saving,
              onEdit: () => setState(() {}),
              onAction: (action) => _operate(byId[node.step.id]!, action),
            ),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Material(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(8),
            child: OutlinedButton.icon(
              onPressed: _saving || _steps.length >= _nodeLimit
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
  }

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
        : _estimating
            ? 'Saves the planning range for $target.'
            : _tool == MagicTool.rewrite && _replaceTitle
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
              ? (_saveSlow ? 'Save pending' : 'Applying…')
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
            footer:
                !widget.standalone && (_review || _estimateEdited) && !keyboard
                    ? _footer()
                    : null,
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
                              if (_estimating)
                                MagicEstimateEditor(
                                  minutes: widget.minutes,
                                  steps: widget.savedSteps,
                                  saved: widget.savedEstimate,
                                  enabled: !_saving,
                                  onChanged: (estimate) => setState(() {
                                    _estimateEdited = true;
                                    _estimateDraft = estimate;
                                  }),
                                )
                              else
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
                              if (!_estimating &&
                                  !_loading &&
                                  !_review &&
                                  _error == null &&
                                  _notice == null)
                                _feedback(
                                    'Your suggestion will appear here for review.'),
                              if (!widget.standalone &&
                                  (_review || _estimateEdited) &&
                                  keyboard) ...[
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

enum _StepAction { up, down, child, delete }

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
    required this.canMoveUp,
    required this.canMoveDown,
    required this.canAddChild,
    required this.enabled,
    required this.onEdit,
    required this.onAction,
  });

  final _StepDraft step;
  final int index;
  final bool canMoveUp;
  final bool canMoveDown;
  final bool canAddChild;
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
                    enabled: canMoveUp,
                    child: const Text('Move up'),
                  ),
                  PopupMenuItem(
                    value: _StepAction.down,
                    enabled: canMoveDown,
                    child: const Text('Move down'),
                  ),
                  if (canAddChild)
                    const PopupMenuItem(
                      value: _StepAction.child,
                      child: Text('Add nested subtask'),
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
