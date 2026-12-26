import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/durable_image_store.dart';
import 'package:momentum/services/portable_records.dart';

void main() {
  const date = '2024-02-29';
  const profile = '__meta_user_profile__';
  const schema = '__meta_schema_version__';
  late Directory root;
  late Directory stage;
  late Directory target;
  late Box<List> source;
  late String image;
  late String hash;

  Future<void> backup() => PortableRecords.export(source, stage, '1.0.1+2');
  Future<Map<String, List>> verify() => PortableRecords.verify(stage, target);
  List slots(int length, int index, Object value) =>
      List<dynamic>.filled(length, null)..[index] = value;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('portable_');
    stage = await root.createTemp('stage_');
    target = Directory('${root.path}/new/attachments');
    Hive.init(root.path);
    Hive.registerAdapter(TaskAdapter(), override: true);
    Hive.registerAdapter(TaskStepAdapter(), override: true);
    source = await Hive.openBox<List>('tasksBox');
    final picked = await File('${root.path}/photo').writeAsString('fixture');
    final images = DurableImageStore(source.path!);
    image = await images.persistPickedImage(picked.path);
    hash = File(image).uri.pathSegments.last;
    await source.put(schema, [5]);
    await source.put(profile, slots(8, 7, image));
  });

  tearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  test('reopens typed steps, unknown metadata and historical images', () async {
    final day = DateTime(2024, 2, 29);
    final task = Task(
      id: 'one',
      task: 'Same title',
      dueDate: day,
      steps: [
        TaskStep(id: 'parent', name: 'Read'),
        TaskStep(id: 'child', name: 'Write', parentId: 'parent'),
      ],
    );
    final option = slots(8, 6, [image])..[7] = image;
    final history = slots(13, 12, [option]);
    final instruction = slots(21, 12, [history])
      ..[16] = [option]
      ..[18] = [image]
      ..[19] = image
      ..[20] = 'unknown';
    final goal = slots(14, 4, image)
      ..[12] = [
        [image]
      ]
      ..[13] = [slots(5, 4, image)];
    await source.putAll({
      date: [task, Task(id: 'two', task: task.task, dueDate: day)],
      '__instruction__item': instruction,
      '__reward_goal__goal': goal,
      '__journey__one': slots(8, 7, image),
      '__journey__web': slots(8, 7, 'https://example.invalid/image'),
      '__draft_journal_$date': [
        {'text': 'draft', 'mood': 'happy'}
      ],
      '__legacy_fixture__': [null, -1, 3.5, false],
      profile: slots(9, 7, image)..[8] = [image],
    });
    await backup();
    final rows = await verify();
    final path = '${target.path}${Platform.pathSeparator}$hash';
    expect(rows[profile]![7], path);
    expect(rows[profile]![8], [path]);
    expect(rows['__instruction__item']![12][0][12][0][6], [path]);
    expect(rows['__instruction__item']![16][0][7], path);
    expect(rows['__instruction__item']![20], 'unknown');
    expect(rows['__reward_goal__goal']![12][0][0], path);
    expect(rows['__reward_goal__goal']![13][0][4], path);
    expect(rows['__journey__one']![7], path);
    expect(rows['__journey__web']![7], 'https://example.invalid/image');
    expect(rows['__legacy_fixture__'], [null, -1, 3.5, false]);
    expect(rows[date]!.cast<Task>().map((task) => task.id), ['one', 'two']);
    expect((rows[date]!.first as Task).steps!.last.parentId, 'parent');
    expect(await stage.list().length, 3);
    expect(await target.exists(), isFalse);
    expect(source.get(profile)![7], image);
    expect(instruction[12][0][12][0][6], [image]);
    final repeated = await verify();
    expect(PortableRecords.digest(repeated), PortableRecords.digest(rows));
  });

  test('recurring occurrences can share step IDs across days', () async {
    final day = DateTime(2024, 2, 29);
    final next = day.add(const Duration(days: 1));
    final first = Task(
      id: 'first',
      task: 'Routine',
      dueDate: day,
      repeatTask: true,
      steps: [TaskStep(id: 'step', name: 'Reuse')],
    );
    await source.put(date, [first]);
    await source.put('2024-03-01', [first.copyWith(id: 'next', dueDate: next)]);
    await backup();
    final rows = await verify();
    for (final key in [date, '2024-03-01']) {
      expect((rows[key]!.single as Task).steps!.single.id, 'step');
    }
  });

  for (final key in [
    '__pending_task_move__',
    '__meta_pending_reward_funding__',
    '__recovery_import_intent_v1__',
    '__meta_dirty_productivity__$date',
    '2024-02-30',
    '__journal__2024-02-30',
    'invalid',
  ]) {
    test('blocks incomplete or malformed row $key', () async {
      await source.put(key, []);
      await expectLater(backup(), throwsFormatException);
      expect(source.containsKey(key), isTrue);
    });
  }

  test('rejects unmanaged paths without copying arbitrary files', () async {
    await source.put(profile, slots(8, 7, source.path!));
    await expectLater(backup(), throwsFormatException);
    expect(await stage.list().isEmpty, isTrue);
    await source.put(profile, slots(8, 7, '../attachments/$hash'));
    await expectLater(backup(), throwsFormatException);
  });

  test('rejects future schema and invalid task rows', () async {
    await source.put(schema, [999]);
    await expectLater(backup(), throwsFormatException);
    await source.put(schema, [5]);
    await source.put(date, ['bad task']);
    await expectLater(backup(), throwsFormatException);
  });

  test('blocks a missing or damaged attachment', () async {
    await backup();
    final copy = File('${stage.path}/$hash');
    await copy.writeAsString('changed');
    await expectLater(verify(), throwsFormatException);
    await copy.delete();
    await expectLater(verify(), throwsFormatException);
    expect(await File(image).readAsString(), 'fixture');
    expect(await target.exists(), isFalse);
  });

  test('blocks a mismatched manifest or altered database', () async {
    await backup();
    final manifest = File('${stage.path}/manifest.json');
    final original = await manifest.readAsString();
    final data = jsonDecode(original) as Map;
    data['rowCount'] = 0;
    await manifest.writeAsString(jsonEncode(data));
    await expectLater(verify(), throwsFormatException);
    await manifest.writeAsString(original);
    await File('${stage.path}/records.hive').writeAsString('invalid');
    await expectLater(verify(), throwsFormatException);
    expect(source.get(profile)![7], image);
    expect(await target.exists(), isFalse);
  });
}
