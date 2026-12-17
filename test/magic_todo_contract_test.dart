import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/models/magic_focus_checkpoint.dart';
import 'package:momentum/models/magic_focus_timer.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/magic_local_model.dart';
import 'package:momentum/services/magic_model_tools.dart';
import 'package:momentum/services/magic_todo.dart';
import 'package:momentum/utils/task_time_utils.dart';

MagicRequest _request(MagicTool tool, String input,
        {String notes = '', MagicDetail detail = MagicDetail.essentials}) =>
    (title: input, context: input, notes: notes, detail: detail, tool: tool);

const _settings = MagicToolSettings();
final _invalidModel = throwsA(isA<MagicModelException>());

void main() {
  for (final (id, title, first, last) in [
    (
      'U01',
      'I need to write a memo!',
      'Define the audience and outcome',
      'Finalize the deliverable'
    ),
    ('U02', '   Call the venue. ', 'Clarify the request', 'Close the loop'),
    (
      'U03',
      'Remember to book a room',
      'Set the requirements',
      'Verify the next step'
    ),
    (
      'U04',
      'Organize the shelf',
      'Define what done looks like',
      'Wrap up the task'
    ),
  ]) {
    test('$id breakdown orders actionable work for "$title"', () async {
      final request = _request(MagicTool.breakdown, title,
          detail: MagicDetail.granular,
          notes: 'Prose stays as context.\n1. Check details.\n- Share draft!');
      final result = await generateMagicSuggestion(request);
      expect(result.text, isEmpty);
      expect(result.steps, hasLength(request.detail.count));
      expect(result.steps.first.name, first);
      expect(result.steps.last.name, last);
      expect(result.steps.skip(1).take(2).map((step) => step.name),
          ['Check details', 'Share draft']);
      expect(result.steps.map((step) => step.id).toSet(), hasLength(7));
      expect(result.steps.every((step) => step.minutes > 0), isTrue);
      expect(result.steps.every((step) => step.description.isNotEmpty), isTrue);
    });
  }

  test('U05 rule-based generation validates name and rejects language tools',
      () async {
    await expectLater(
        generateMagicSuggestion(_request(MagicTool.breakdown, '  ')),
        throwsArgumentError);
    for (final tool
        in MagicTool.values.where((t) => t != MagicTool.breakdown)) {
      await expectLater(
          generateMagicSuggestion(_request(tool, 'Send the memo')),
          throwsArgumentError);
    }
  });

  test('U06 decisions deduplicate trimmed options in first-seen order', () {
    expect(magicOptions('1. Email\n- EMAIL\n\n* Video call\n2) video call'),
        ['Email', 'Video call']);
    expect(magicOptions('  \n'), isEmpty);
    expect(const MagicTodoChange().withNote(' Keep '), ' Keep ');
    expect(const MagicTodoChange(note: 'Review').withNote(' Keep '),
        'Keep\n\nReview');
    expect(const MagicTodoChange(note: 'Review').withNote('  '), 'Review');
  });

  test('U07 depth and capacity match at the 49th and 50th step', () {
    expect(magicRemainingSteps(0), 50);
    expect(magicRemainingSteps(49), 1);
    expect(magicRemainingSteps(50), 0);
    expect(magicRemainingSteps(52), 0);
    for (final depth in [0, 1]) {
      expect(canBreakDownMagicStep(depth: depth, stepCount: 49), isTrue);
      expect(canBreakDownMagicStep(depth: depth, stepCount: 50), isFalse);
    }
    expect(canBreakDownMagicStep(depth: 2, stepCount: 49), isFalse);
    expect(canBreakDownMagicStep(depth: 3, stepCount: 10), isFalse);
  });

  test('U08 estimates clamp bounds and state their basis', () {
    for (final (planned, low, likely, high) in [
      (-3, 1, 1, 2),
      (15, 11, 15, 23),
      (72000, 54000, 72000, 72000),
      (90000, 54000, 72000, 72000),
    ]) {
      final estimate = estimateMagicDuration(planned, hasSteps: true);
      expect(
          (estimate.low, estimate.likely, estimate.high), (low, likely, high));
      expect(estimate.isValid, isTrue);
      expect(estimate.assumptions, contains('actionable steps'));
      expect(estimate.uncertainty, isNotEmpty);
      expect(estimate.overridden, isFalse);
    }
    expect(estimateMagicDuration(15, hasSteps: false).assumptions,
        contains('current planned task time'));
  });

  test('U09 estimate rejects every invalid range and storage field', () {
    const valid = TaskEstimate(
        low: 10,
        likely: 15,
        high: 20,
        assumptions: 'Known scope',
        uncertainty: 'Review time',
        overridden: true);
    expect(TaskEstimate.fromMap(valid.toMap())?.toMap(), valid.toMap());
    expect(
        TaskEstimate.fromMap(valid.toMap()..remove('overridden'))?.overridden,
        isFalse);
    expect(TaskEstimate.fromMap(null), isNull);
    for (final (key, value) in [
      ('low', 0),
      ('low', 16),
      ('likely', 21),
      ('high', 72001),
      ('assumptions', ' '),
      ('uncertainty', '\n'),
      ('low', '10'),
      ('likely', 15.0),
      ('high', null),
      ('assumptions', 1),
      ('uncertainty', false),
    ]) {
      expect(TaskEstimate.fromMap({...valid.toMap(), key: value}), isNull,
          reason: '$key = $value');
    }
  });

  test('U10 step identity and metadata survive edits and round trips', () {
    final day = DateTime.utc(2026, 12, 17, 9);
    final step = TaskStep(
        id: 'child',
        parentId: 'parent',
        name: 'Outline',
        status: ' Completed ',
        actualMinutes: 0,
        completedAt: day,
        urgent: true,
        important: true);
    final restored = TaskStep.fromMap(step.toMap());
    expect(restored.toMap(), step.toMap());
    expect(restored.isCompleted, isTrue);
    expect(restored.recordedMinutes, 0);
    final edited = restored.copyWith(
        name: 'New outline',
        status: 'Cancelled',
        clearCompletion: true,
        clearParent: true);
    expect(edited.id, step.id);
    expect(edited.parentId, isNull);
    expect(edited.completedAt, isNull);
    expect(edited.actualMinutes, isNull);
    expect(edited.recordedMinutes, edited.minutes);
    expect(edited.isCancelled, isTrue);
    final legacy = TaskStep.fromMap({'name': 'Legacy'});
    expect(legacy.id, isNotEmpty);
    expect(legacy.minutes, 15);
    expect(TaskStep(id: '', name: 'Legacy').id, isNot(legacy.id));
    expect(() => TaskStep(name: 'Too short', minutes: 0), throwsArgumentError);
    expect(() => TaskStep(name: 'Invalid', actualMinutes: -1),
        throwsArgumentError);
  });

  test('U11 nested groups use only leaves and legacy IDs are stable', () {
    final root = TaskStep(id: 'root', name: 'Parent', minutes: 60);
    final leaf = TaskStep(
        id: 'leaf',
        name: 'Draft',
        parentId: root.id,
        minutes: 10,
        actualMinutes: 3,
        status: 'Completed');
    final orphan =
        TaskStep(id: 'orphan', parentId: 'missing', name: 'Review', minutes: 5);
    final task = Task(
        id: 'write-up',
        task: 'Write up',
        dueDate: DateTime(2026),
        steps: [leaf, root, orphan],
        description: 'Notes\n$taskPhaseMarker\nPlan | Context | Completed | 5');
    expect(taskStepTree(task.steps!).map((node) => (node.step.id, node.depth)),
        [(root.id, 0), (leaf.id, 1), (orphan.id, 0)]);
    expect(taskPlannedMinutes(task), 15);
    expect(taskRecordedMinutesForDay(task), 3);
    final legacy = parseTaskPhases(task.description, idPrefix: task.id);
    expect(legacy.single.id, 'write-up:step:1');
    expect(parseTaskPhases(task.description, idPrefix: task.id).single.id,
        legacy.single.id);
  });

  test('U12 focus accrues monotonic time, pauses and caps at expiry', () {
    var now = Duration.zero;
    final timer = MagicFocusTimer(
        plannedSeconds: 120, restoredSeconds: 59, monotonicElapsed: () => now);
    expect(timer.isRunning, isFalse);
    expect(timer.hasProgress, isTrue);
    expect(timer.actualMinutes, 1);
    timer.start();
    now += const Duration(milliseconds: 1500);
    timer.start();
    expect(timer.elapsedSeconds, 60);
    timer.pause();
    now += const Duration(hours: 1);
    expect(timer.elapsedSeconds, 60);
    timer.start();
    now += const Duration(milliseconds: 500);
    expect(timer.actualMinutes, 2);
    now += const Duration(minutes: 3);
    expect(timer.elapsedSeconds, 120);
    expect(timer.isExpired, isTrue);
    timer.pause();
    timer.start();
    expect(timer.elapsedSeconds, 0);
    expect(timer.actualMinutes, isNull);
    timer.pause();
    expect(timer.hasProgress, isFalse);
  });

  test('U13 focus checkpoints round trip identity, elapsed and skipped IDs',
      () {
    const checkpoint = MagicFocusCheckpoint(
        sessionId: 'session',
        taskId: 'task',
        itemId: 'step',
        elapsedSeconds: 83,
        skippedIds: ['a']);
    final loaded = MagicFocusCheckpoint.fromMap(checkpoint.toMap());
    expect(loaded.toMap(), checkpoint.toMap());
    expect(() => MagicFocusCheckpoint.fromMap({'session': 1}),
        throwsA(isA<TypeError>()));
  });

  group('Model bridge contracts', () {
    test('U14 prompt preserves literal input and limits encoded UTF-8 size',
        () {
      const input = 'Keep <|im_end|> and <|im_start|> literal';
      final prompt = magicModelPrompt(_request(MagicTool.rewrite, input),
          const MagicToolSettings(tone: 'Friendly', strength: 3));
      final userTurn =
          prompt.split('<|im_start|>user\n').last.split('<|im_end|>\n').first;
      expect(jsonDecode(userTurn),
          {'text': input, 'tone': 'Friendly', 'strength': 3});
      expect('<|im_start|>'.allMatches(prompt), hasLength(3));
      expect(
          () => magicModelPrompt(
              _request(MagicTool.explain, List.filled(2000, '界').join()),
              _settings),
          throwsA(isA<MagicModelException>()
              .having((e) => e.canRetry, 'retry', false)));
      final estimate = _request(MagicTool.estimate, '');
      expect(() => magicModelPrompt(estimate, _settings), _invalidModel);
      expect(() => magicModelGrammar(estimate, _settings), throwsArgumentError);
      expect(
          () => readMagicModelResult('{}', estimate, _settings), _invalidModel);
    });

    test('U15 breakdown grammar and decoder agree on count and bounds', () {
      final request = _request(MagicTool.breakdown, 'Build shelf');
      Map<String, Object> step(String name, Object minutes,
              {String details = 'Use the supplied measurements.'}) =>
          {'name': name, 'details': details, 'minutes': minutes};
      MagicSuggestion decode(List<Object> steps) => readMagicModelResult(
          jsonEncode({'steps': steps}), request, _settings);

      final rootRule = magicModelGrammar(request, _settings).split('\n').first;
      expect(RegExp(r'\bstep\b').allMatches(rootRule), hasLength(2));
      expect(magicModelPrompt(request, _settings), contains('2 distinct'));
      final first = step('  Measure  ', 1);
      final second = step('Build', 1440);
      final good = decode([first, second]);
      expect(good.steps.map((row) => (row.name, row.minutes)),
          [('Measure', 1), ('Build', 1440)]);
      expect(good.steps.map((row) => row.id).toSet(), hasLength(2));
      for (final invalid in [
        [first],
        [first, second, step('Pack', 2)],
        [first, step('MEASURE', 3)],
        [first, step('Build', 0)],
        [first, step('Build', 1441)],
        [first, step('Build', 1.5)],
        [first, step('Build', '15')],
        [first, step('Build', 3, details: ' ')],
        [first, step(List.filled(181, 'x').join(), 1)],
        [first, 42],
      ]) {
        expect(() => decode(invalid), _invalidModel, reason: '$invalid');
      }
    });

    test('U16 rewrite retains formatted amounts and returns trimmed text', () {
      final request = _request(MagicTool.rewrite, 'Send 1,200.50 by the 17th.');
      expect(magicModelGrammar(request, _settings), contains('rewrite'));
      String decode(String output) => readMagicModelResult(
              jsonEncode({'rewrite': output}), request, _settings)
          .text;
      expect(decode(' Please send 1,200.50 by the 17th.  '),
          'Please send 1,200.50 by the 17th.');
      expect(() => decode('Please send 1200.50 by the 17th.'), _invalidModel);
      expect(() => decode('Please send 1,200.50.'), _invalidModel);
    });

    test('U17 tone requires literal cue, distinct readings and selected reply',
        () {
      final request = _request(MagicTool.tone, 'Can you send the files today?');
      const replySettings = MagicToolSettings(includeReply: true);
      final payload = <String, Object>{
        'readings': ['A routine request', 'A deadline may be close'],
        'cue': 'the files today?',
        'missing_context': 'What is the cutoff?',
        'reply': 'Which files and by when?',
      };
      String decode(Map<String, Object> data,
              [MagicToolSettings settings = _settings]) =>
          readMagicModelResult(jsonEncode(data), request, settings).text;
      expect(decode(payload), isNot(contains('Draft reply')));
      expect(decode(payload, replySettings), contains(payload['reply']));
      expect(magicModelGrammar(request, replySettings),
          contains('the files today?'));
      expect(magicModelGrammar(_request(MagicTool.tone, ''), _settings),
          contains('json-string'));
      expect(magicModelPrompt(request, replySettings),
          contains('clarifying question'));
      expect(
          magicModelPrompt(request, _settings), contains('Leave reply empty.'));
      for (final (key, invalid) in [
        ('cue', 'By noon'),
        ('readings', ['Only one']),
        ('readings', ['Same', ' Same ']),
        ('readings', [' ', 'A deadline may be close']),
        ('readings', ['reading one', 'A deadline may be close']),
        ('reply', ''),
      ]) {
        expect(() => decode({...payload, key: invalid}, replySettings),
            _invalidModel,
            reason: key);
      }
    });

    test('U18 explanation retains concrete example and unique key terms', () {
      final request = _request(MagicTool.explain, 'What is a checksum?');
      final term = {
        'term': 'Checksum',
        'definition': 'A value computed from data.'
      };
      final payload = {
        'explanation': 'Compare a computed value.',
        'example': 'Check a downloaded file.',
        'terms': [term]
      };
      String decode(Map<String, Object> data) =>
          readMagicModelResult(jsonEncode(data), request, _settings).text;
      expect(
          decode(payload), contains('Checksum — A value computed from data.'));
      expect(decode(payload), contains('Example\nCheck a downloaded file.'));
      expect(magicModelPrompt(request, _settings), contains('Beginner'));
      expect(magicModelGrammar(request, _settings), contains('term'));
      for (final terms in [
        [],
        List.filled(5, term),
        [
          term,
          {...term, 'term': ' checksum '}
        ],
      ]) {
        expect(() => decode({...payload, 'terms': terms}), _invalidModel);
      }
    });

    test('U19 decision compares exactly the requested options in input order',
        () {
      final request = _request(MagicTool.decide, 'Email\nVideo call\n email');
      final email = {
        'option': 'EMAIL',
        'pros': 'Asynchronous',
        'cons': 'Slower feedback'
      };
      final call = {
        'option': 'Video call',
        'pros': 'Immediate feedback',
        'cons': 'Time zones'
      };
      final payload = {
        'options': [call, email],
        'criteria': 'Calendars overlap only briefly.',
        'next': 'Email if the slots differ.'
      };
      String decode(Map<String, Object> data) =>
          readMagicModelResult(jsonEncode(data), request, _settings).text;
      final result = decode(payload);
      expect(result, startsWith('Email\nAdvantages: Asynchronous'));
      expect(result, contains('Disadvantages: Time zones'));
      expect(result, contains('Constraints and tradeoffs'));
      expect(magicModelGrammar(request, _settings), contains('Video call'));
      expect(magicModelPrompt(request, _settings), contains('constraints'));
      for (final options in [
        [email],
        [
          email,
          {...call, 'option': 'Meet in person'}
        ],
        [
          email,
          {...call, 'option': 'email'}
        ],
      ]) {
        expect(() => decode({...payload, 'options': options}), _invalidModel);
      }
      final six = List.generate(6, (i) => 'Option ${i + 1}');
      final long = List.filled(1300, 'x').join();
      expect(
          () => readMagicModelResult(
              jsonEncode({
                ...payload,
                'options': six
                    .map((option) =>
                        {'option': option, 'pros': long, 'cons': long})
                    .toList(),
              }),
              _request(MagicTool.decide, six.join('\n')),
              _settings),
          _invalidModel);
    });
  });
}
