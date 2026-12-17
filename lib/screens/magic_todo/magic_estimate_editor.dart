import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/task_estimate.dart';
import '../../models/task_step.dart';
import '../../services/magic_todo.dart';
import 'magic_todo_layout.dart';

class MagicEstimateEditor extends StatefulWidget {
  const MagicEstimateEditor({
    super.key,
    required this.minutes,
    required this.steps,
    required this.saved,
    required this.onChanged,
    required this.enabled,
  });

  final int minutes;
  final List<TaskStep> steps;
  final TaskEstimate? saved;
  final ValueChanged<TaskEstimate?> onChanged;
  final bool enabled;

  @override
  State<MagicEstimateEditor> createState() => _MagicEstimateEditorState();
}

class _MagicEstimateEditorState extends State<MagicEstimateEditor> {
  final _fields = List.generate(5, (_) => TextEditingController());
  TaskEstimate? _suggested;
  bool _show = false;
  bool _valid = true;

  @override
  void initState() {
    super.initState();
    if (widget.saved case final saved?) _display(saved);
  }

  void _display(TaskEstimate estimate) {
    _suggested = estimate;
    final values = [
      estimate.low.toString(),
      estimate.likely.toString(),
      estimate.high.toString(),
      estimate.assumptions,
      estimate.uncertainty,
    ];
    for (var i = 0; i < values.length; i++) {
      _fields[i].text = values[i];
    }
    _show = true;
    _valid = true;
  }

  void _update() {
    final estimate = TaskEstimate(
      low: int.tryParse(_fields[0].text) ?? 0,
      likely: int.tryParse(_fields[1].text) ?? 0,
      high: int.tryParse(_fields[2].text) ?? 0,
      assumptions: _fields[3].text.trim(),
      uncertainty: _fields[4].text.trim(),
    );
    setState(() => _valid = estimate.isValid);
    final suggested = _suggested!;
    final baseline = suggested.toMap();
    final changed = suggested.overridden ||
        estimate.toMap().entries.any((field) =>
            field.key != 'overridden' && field.value != baseline[field.key]);
    widget.onChanged(estimate.isValid
        ? TaskEstimate(
            low: estimate.low,
            likely: estimate.likely,
            high: estimate.high,
            assumptions: estimate.assumptions,
            uncertainty: estimate.uncertainty,
            overridden: changed,
          )
        : null);
  }

  @override
  void dispose() {
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MagicPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Time estimate', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          const Text('Plan a range in minutes. You can adjust every field.'),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: widget.enabled
                ? () {
                    setState(() => _display(estimateMagicDuration(
                        widget.minutes,
                        hasSteps: widget.steps.isNotEmpty)));
                    _update();
                  }
                : null,
            child: Text(_show ? 'Recalculate estimate' : 'Generate estimate'),
          ),
          if (_show) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final (index, label) in [
                  (0, 'Low'),
                  (1, 'Likely'),
                  (2, 'High'),
                ])
                  SizedBox(
                    width: 125,
                    child: TextField(
                      controller: _fields[index],
                      enabled: widget.enabled,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(5),
                      ],
                      decoration: InputDecoration(labelText: '$label minutes'),
                      onChanged: (_) => _update(),
                    ),
                  ),
              ],
            ),
            for (final (index, label) in [
              (3, 'Assumptions'),
              (4, 'Uncertainty')
            ])
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: TextField(
                  controller: _fields[index],
                  enabled: widget.enabled,
                  minLines: 2,
                  maxLines: 4,
                  maxLength: 1000,
                  decoration: InputDecoration(labelText: label),
                  onChanged: (_) => _update(),
                ),
              ),
            if (!_valid)
              const Text(
                  'Use 1–72,000 minutes in low, likely, high order and fill both notes.'),
          ],
        ],
      ),
    );
  }
}
