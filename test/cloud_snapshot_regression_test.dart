import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/cloud_snapshot.dart';

const _bucket = '2024-02-29';
final _day = DateTime(2024, 2, 29);

void main() {
  test('canonical record wins over its archived alias in either order', () {
    final local = _localTask();
    final indexed = <String, List<(String, Task)>>{
      'task-identity': [(_bucket, local)],
      'old-server-key': [(_bucket, local)],
    };
    final canonical = _row('task-identity', title: 'Current title');
    final alias = _row('old-server-key', title: 'Archived title');

    for (final rows in [
      [alias, canonical],
      [canonical, alias],
    ]) {
      final retired = <String>{};
      final result = validateCloudSnapshot(
        rows,
        index: indexed,
        retired: retired,
        pendingMutationFor: (_) => null,
      );
      expect(result.tasks.keys, ['task-identity']);
      expect(result.present, {'task-identity', 'old-server-key'});
      expect(result.blocked, isEmpty);
      expect(result.unresolved, 0);
      expect(retired, {'old-server-key'});
      final accepted = result.tasks.values.single;
      final saved = accepted.task;
      expect(accepted.records, [(_bucket, local)]);
      expect(accepted.recordId, 'row-task-identity');
      expect(accepted.updatedAt, '2024-03-01T00:00:00Z');
      expect(saved.id, local.id);
      expect(saved.legacyCloudId, isNull);
      expect(saved.task, 'Current title');
      expect(saved.description, 'Local notes');
      expect(saved.dueDate, _day);
      expect(saved.magicEstimate!.toMap(), local.magicEstimate!.toMap());
      expect(saved.steps!.map((step) => step.toMap()),
          local.steps!.map((step) => step.toMap()));
    }
  });

  test('ambiguous aliases are quarantined without retiring either identity',
      () {
    final retired = <String>{};
    final unrelated = _row('unrelated', title: 'Independent task')
      ..['entity_id'] = 'unrelated';
    final result = validateCloudSnapshot(
      [
        _row('old-server-key', title: 'First candidate'),
        unrelated,
        _row('another-key', title: 'Second candidate'),
      ],
      index: const {},
      retired: retired,
      pendingMutationFor: (_) => null,
    );

    expect(result.present, {'old-server-key', 'another-key', 'unrelated'});
    expect(result.blocked, {'old-server-key', 'another-key'});
    expect(result.unresolved, 1);
    expect(retired, isEmpty);
    expect(result.tasks.keys, ['unrelated']);
    expect(result.tasks.values.single.task.task, 'Independent task');
  });

  test('duplicate keys and malformed revisions cannot change local identity',
      () {
    final local = _localTask();
    final result = validateCloudSnapshot(
      [
        _row('task-identity', title: 'First title'),
        _row('task-identity', title: 'Second title'),
        _row('incorrect-revision')..['updated_at'] = 42,
      ],
      index: {
        'task-identity': [(_bucket, local)],
      },
      retired: {},
      pendingMutationFor: (_) => null,
    );

    expect(result.present, {'task-identity', 'incorrect-revision'});
    expect(result.blocked, {'task-identity', 'incorrect-revision'});
    expect(result.tasks, isEmpty);
    expect(result.unresolved, 2);
    expect(local.task, 'Local title');
    expect(local.legacyCloudId, 'old-server-key');
  });
}

Task _localTask() => Task(
      id: 'task-identity',
      legacyCloudId: 'old-server-key',
      task: 'Local title',
      description: 'Local notes',
      dueDate: _day,
      steps: [
        TaskStep(id: 'parent', name: 'Plan'),
        TaskStep(id: 'child', parentId: 'parent', name: 'Check'),
      ],
      magicEstimate: const TaskEstimate(
        low: 10,
        likely: 20,
        high: 30,
        assumptions: 'Known steps',
        uncertainty: 'Review time',
      ),
    );

Map<String, dynamic> _row(String key, {String title = 'Remote title'}) => {
      'task_id': key,
      'entity_id': 'task-identity',
      'title': title,
      'due_date': _bucket,
      '_id': 'row-$key',
      'updated_at': '2024-03-01T00:00:00Z',
    };
