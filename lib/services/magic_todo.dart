import 'package:flutter/foundation.dart';

import '../models/task_step.dart';

enum MagicDetail {
  essentials('Essentials', 2),
  brief('Brief', 3),
  balanced('Balanced', 4),
  detailed('Detailed', 5),
  granular('Granular', 7);

  const MagicDetail(this.label, this.count);
  final String label;
  final int count;
}

enum MagicTool {
  breakdown('Breakdown'),
  rewrite('Rewrite'),
  tone('Tone Check'),
  explain('Explain'),
  decide('Decide');

  const MagicTool(this.label);
  final String label;

  String get action => switch (this) {
        breakdown => 'Suggest subtasks',
        rewrite => 'Suggest a rewrite',
        tone => 'Check tone',
        explain => 'Explain task',
        decide => 'Compare options',
      };
}

typedef MagicRequest = ({
  String title,
  String notes,
  String context,
  MagicDetail detail,
  MagicTool tool,
});

typedef MagicSuggestion = ({List<TaskStep> steps, String text});

class MagicTodoChange {
  const MagicTodoChange({
    this.steps = const [],
    this.title,
    this.note,
  });

  final List<TaskStep> steps;
  final String? title;
  final String? note;

  String withNote(String existing) => note == null
      ? existing
      : [existing.trim(), note!].where((part) => part.isNotEmpty).join('\n\n');
}

Future<MagicSuggestion> generateMagicSuggestion(MagicRequest request) =>
    compute(_generate, request, debugLabel: 'Magic Todo suggestions');

List<String> magicOptions(String input) {
  final options = <String, String>{};
  for (final line in input.split('\n')) {
    final option = _cleanLine(line);
    if (option.isNotEmpty) {
      options.putIfAbsent(option.toLowerCase(), () => option);
    }
  }
  return options.values.toList();
}

MagicSuggestion _generate(MagicRequest request) {
  final title = request.title.trim();
  final notes = request.notes.trim();
  final context = request.context.trim();
  if (title.isEmpty) throw ArgumentError('A task name is required.');

  switch (request.tool) {
    case MagicTool.breakdown:
      return (steps: _breakdown(title, notes, request.detail), text: '');
    case MagicTool.rewrite:
      return (steps: const [], text: _rewrite(title));
    case MagicTool.tone:
      final source = context.isEmpty ? _source(title, notes) : context;
      final direct = RegExp(
              r'\b(asap|immediately|must|obviously|just do|never)\b',
              caseSensitive: false)
          .allMatches(source)
          .map((match) => match[0]!.toLowerCase())
          .toSet();
      final assessment = direct.isEmpty
          ? 'The wording reads as direct and neutral. If someone else will act on it, make the request and timing clear.'
          : 'The wording may feel urgent or forceful around “${direct.join('”, “')}”. A specific deadline or reason can make the request clearer.';
      return (
        steps: const [],
        text:
            '$assessment\n\nSuggested wording\n${_rewrite(source, soften: true)}',
      );
    case MagicTool.explain:
      final start = _noteActions(notes).firstOrNull ??
          _breakdown(title, notes, MagicDetail.brief).first.description;
      return (
        steps: const [],
        text: [
          'Goal\n${_rewrite(title)}',
          'Start here\n$start',
          'Done when\nThe outcome in the task title is complete and any requirements in your notes have been checked.',
          if (context.isNotEmpty) 'To clarify\n$context',
        ].join('\n\n'),
      );
    case MagicTool.decide:
      final options = magicOptions(context);
      if (options.length < 2) throw ArgumentError('Two options are required.');
      final first = options[0];
      final second = options[1];
      return (
        steps: const [],
        text: [
          'Decision\n$title',
          [
            'Compare the options',
            for (final option in options) '• $option',
            'Check effort, deadline and what happens if you change course.',
            if (notes.isNotEmpty)
              'Use any requirements in your task notes to rule out options.',
          ].join('\n'),
          'Next move\nIf $first and $second both meet the requirements, start with the easier one to reverse. If one is ruled out by a deadline or requirement, use that to narrow the choice.',
        ].join('\n\n'),
      );
  }
}

String _source(String title, String notes) =>
    [title, if (notes.isNotEmpty) notes].join('. ');

String _cleanLine(String line) =>
    line.replaceFirst(RegExp(r'^\s*(?:[-*•]|\d+[.)])\s+'), '').trim();

String _rewrite(String text, {bool soften = false}) {
  var result = text.trim().replaceAll(RegExp(r'[ \t]+'), ' ');
  result = result.replaceFirst(
      RegExp(
          r'^(?:i (?:need|have|want) to |remember to |make sure to |to do:\s*)',
          caseSensitive: false),
      '');
  if (soften) {
    result = result
        .replaceAll(
            RegExp(r'\bASAP\b', caseSensitive: false), 'as soon as feasible')
        .replaceAll(RegExp(r'\bmust\b', caseSensitive: false), 'should')
        .replaceAll(RegExp(r'\bobviously\s*', caseSensitive: false), '')
        .replaceAll(RegExp(r'\bimmediately\b', caseSensitive: false),
            'as soon as feasible')
        .replaceAll(RegExp(r'!+'), '.');
  }
  if (result.trim().isEmpty) return text.trim();
  result = result.trim().replaceFirst(RegExp(r'[.!]+$'), '');
  return result.isEmpty
      ? text.trim()
      : '${result[0].toUpperCase()}${result.substring(1)}';
}

Iterable<String> _noteActions(String notes) => notes
    .split('\n')
    .where((line) => RegExp(r'^\s*(?:[-*•]|\d+[.)])\s+').hasMatch(line))
    .map(_cleanLine)
    .where((line) => line.isNotEmpty)
    .map(_rewrite);

List<TaskStep> _breakdown(String title, String notes, MagicDetail detail) {
  final subject = _rewrite(title).replaceFirst(RegExp(r'[.!?]+$'), '');
  final estimate = _plan(subject);

  final first = TaskStep(
    name: estimate.first.$1,
    description: estimate.first.$2,
    minutes: 5,
  );
  final middleCount = detail.count == 2 ? 1 : detail.count - 2;
  final middle = [
    for (final item in _noteActions(notes).take(middleCount))
      TaskStep(name: item, description: 'From your task notes.', minutes: 10),
    for (final (name, description, minutes) in estimate.skip(1).take(5))
      TaskStep(name: name, description: description, minutes: minutes),
  ];
  final last = estimate.last;
  return [
    if (detail.count != 2) first,
    ...middle.take(middleCount),
    TaskStep(name: last.$1, description: last.$2, minutes: last.$3),
  ];
}

List<(String, String, int)> _plan(String subject) {
  final verb = subject.toLowerCase().split(RegExp(r'\s+')).first;
  switch (verb) {
    case 'write':
    case 'draft':
    case 'prepare':
    case 'create':
    case 'present':
      return [
        (
          'Define the audience and outcome',
          'Who is “$subject” for, and what should they take away?',
          5
        ),
        (
          'Outline the main points',
          'Write down the key messages or sections for “$subject”.',
          10
        ),
        (
          'Collect reference material',
          'Gather examples, facts and assets you can use.',
          10
        ),
        (
          'Build a first draft',
          'Work through the outline before polishing individual sections.',
          20
        ),
        (
          'Fill gaps and verify details',
          'Check names, facts and any missing sections.',
          10
        ),
        (
          'Polish the draft',
          'Read it through for clarity and remove repetition.',
          10
        ),
        (
          'Finalize the deliverable',
          'Run a final check against the brief and save or share the finished work.',
          5
        ),
      ];
    case 'call':
    case 'email':
    case 'message':
    case 'contact':
    case 'ask':
      return [
        (
          'Clarify the request',
          'Write down the outcome you want from “$subject”.',
          5
        ),
        (
          'Gather the key details',
          'Find the contact information and write a short list of points to cover.',
          5
        ),
        (
          'Choose a time or channel',
          'Pick a time or channel that fits the recipient.',
          5
        ),
        (
          'Make contact',
          'State the reason for reaching out and make the request clear.',
          10
        ),
        ('Agree on the next action', 'Confirm who will act and by when.', 5),
        (
          'Record the response',
          'Keep any decisions and useful details with the task.',
          5
        ),
        (
          'Close the loop',
          'Send a recap or set a follow-up if a response is still needed.',
          5
        ),
      ];
    case 'buy':
    case 'order':
    case 'book':
    case 'reserve':
      return [
        (
          'Set the requirements',
          'List the budget, timing and must-haves for “$subject”.',
          5
        ),
        (
          'Check available options',
          'Find a small set of options that meet the requirements.',
          10
        ),
        (
          'Compare the total cost',
          'Include delivery, fees, travel or cancellation terms.',
          10
        ),
        (
          'Choose an option',
          'Check it against your must-haves and verify availability.',
          5
        ),
        (
          'Complete the purchase or booking',
          'Check the final details before confirming.',
          10
        ),
        (
          'Save the confirmation',
          'Keep the receipt, reference number or itinerary handy.',
          5
        ),
        (
          'Verify the next step',
          'Check delivery, pickup or arrival details and add a reminder if needed.',
          5
        ),
      ];
    default:
      return [
        (
          'Define what done looks like',
          'Write down the outcome you expect from “$subject”.',
          5
        ),
        (
          'Start with one concrete action',
          'Choose a small action that directly moves “$subject” forward.',
          10
        ),
        (
          'Gather what you need',
          'Collect the materials, information or access needed for the remaining work.',
          10
        ),
        (
          'Do the main work',
          'Use the first action as a starting point and work toward the intended outcome.',
          20
        ),
        (
          'Handle anything blocking progress',
          'Resolve missing details or record a specific follow-up.',
          10
        ),
        (
          'Check the result',
          'Compare your work with the outcome and address gaps.',
          10
        ),
        (
          'Wrap up the task',
          'Save the result and capture any follow-up as its own task.',
          5
        ),
      ];
  }
}
