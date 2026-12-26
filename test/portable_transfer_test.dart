import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/durable_image_store.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/portable_backup.dart';
import 'package:momentum/services/portable_records.dart';

// Simulate document selection at the native boundary. Only the synthetic
// plaintext staging files are kept here. The JVM suite covers encryption.
class _Picker {
  final key = List.filled(8, '0123abcd').join();
  final documents = <Map<String, List<int>>>[];
  int? selection = 0;
  bool cancelSecondSave = false;
  Future<void> Function()? afterFirstSave;

  Future<Object?> handle(MethodCall call) async {
    if (call.method == 'newKey') return key;
    if (call.method == 'version') return '1.0.1+2';
    final args = call.arguments as Map;
    if (args['key'] != key) throw PlatformException(code: 'invalid_backup');
    final stage = Directory(args['directory'] as String);
    if (call.method == 'save') {
      if (cancelSecondSave && documents.length == 1) return null;
      final document = <String, List<int>>{};
      await for (final file in stage.list(followLinks: false)) {
        if (file is! File) throw StateError('Unexpected staged directory');
        document[file.uri.pathSegments.last] = await file.readAsBytes();
      }
      documents.add(document);
      if (documents.length == 1) await afterFirstSave?.call();
      return 'content://fixture/${documents.length}';
    }
    if (call.method == 'open') {
      final index = selection;
      if (index == null) return false;
      for (final file in documents[index].entries) {
        final destination = File.fromUri(stage.uri.resolve(file.key));
        await destination.writeAsBytes(file.value);
      }
      return true;
    }
    throw MissingPluginException(call.method);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('momentum/backup');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final first = DateTime(2024, 2, 29);
  final next = DateTime(2024, 3, 1);
  late Directory root;
  late Directory sourceCache;
  late Directory targetCache;
  late Directory targetStore;
  late HiveService source;
  late HiveService target;
  late PortableBackup sender;
  late PortableBackup receiver;
  late _Picker picker;
  late String key;
  late String originalPhoto;

  Box<List> box(HiveService service) => Hive.box<List>(service.boxName);
  String digest(HiveService service) =>
      PortableRecords.digest(box(service).toMap().cast<String, List>());
  Directory attachments() => DurableImageStore(box(target).path!).directory;

  Future<void> restartTarget() async {
    await box(target).close();
    target = HiveService.forTesting(boxName: 'target');
    await target.init(storagePath: targetStore.path);
    receiver = PortableBackup(target, cache: () async => targetCache);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('momentum_transfer_test_');
    final sourceStore = await root.createTemp('source_');
    targetStore = await root.createTemp('target_');
    sourceCache = await root.createTemp('out_');
    targetCache = await root.createTemp('in_');
    Hive.init(root.path);
    source = HiveService.forTesting(boxName: 'source');
    target = HiveService.forTesting(boxName: 'target');
    await source.init(storagePath: sourceStore.path);
    await target.init(storagePath: targetStore.path);
    picker = _Picker();
    messenger.setMockMethodCallHandler(channel, picker.handle);
    sender = PortableBackup(source, cache: () async => sourceCache);
    receiver = PortableBackup(target, cache: () async => targetCache);
    key = await sender.newKey();

    final picked = File.fromUri(root.uri.resolve('photo'));
    await picked.writeAsString('fixture');
    originalPhoto = await source.persistPickedImage(picked.path);
    await source.saveUserProfile(source.getUserProfile().copyWith(
          fullName: 'Test profile',
          profilePhotoPath: originalPhoto,
        ));
    final moved = Task(
      id: 'moved',
      task: 'Same title',
      dueDate: first,
      steps: [
        TaskStep(id: 'parent', name: 'Plan'),
        TaskStep(id: 'child', name: 'Check', parentId: 'parent'),
      ],
    );
    await source.addTask(first, moved);
    await source.addTask(
        first, Task(id: 'stays', task: moved.task, dueDate: first));
    await source.saveTaskChanges(moved, moved.copyWith(dueDate: next));
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await Hive.close();
    await root.delete(recursive: true);
  });

  test('both copies verify and restore once across distinct stores', () async {
    final original = digest(source);
    final empty = digest(target);
    final result = (await sender.savePair(key))!;
    expect(result.records, box(source).length);
    expect(result.images, 1);
    expect(result.changedDuringExport, isFalse);
    expect(picker.documents, hasLength(2));
    expect(picker.documents.first, equals(picker.documents.last));
    expect(await sourceCache.list().isEmpty, isTrue);

    for (final index in [0, 1]) {
      picker.selection = index;
      final verified = (await receiver.verify(key))!;
      expect(verified.records, result.records);
      expect(verified.images, result.images);
      expect(digest(target), empty);
      expect(await attachments().exists(), isFalse);
    }

    expect((await receiver.restore(key))!.alreadyRestored, isFalse);
    final imported = digest(target);
    await restartTarget();
    expect(digest(target), imported);
    final profile = target.getUserProfile();
    expect(profile.fullName, 'Test profile');
    final file = File(profile.profilePhotoPath);
    expect(file.parent.path, attachments().path);
    expect(file.path, isNot(originalPhoto));
    expect(await file.readAsString(), 'fixture');
    final photos = target.getAllJourneyEntries().where((e) => e.hasImage);
    expect(photos.single.imageUrl, file.path);
    final stayed = target.findStoredTask('stays')!;
    final moved = target.findStoredTask('moved')!;
    expect(stayed.task, moved.task);
    expect(stayed.dueDate, first);
    expect(moved.dueDate, next);
    expect(moved.steps!.map((step) => step.id), ['parent', 'child']);
    expect(moved.steps!.last.parentId, 'parent');

    picker.selection = 0;
    expect((await receiver.restore(key))!.alreadyRestored, isTrue);
    expect(digest(target), imported);
    expect(await attachments().list().length, 1);
    expect(await targetCache.list().isEmpty, isTrue);
    expect(digest(source), original);
    expect(await File(originalPhoto).readAsString(), 'fixture');

    // A local-only row makes this a different planner even if all backed-up
    // records still match. Do not describe this as an exact repeat.
    await box(target).put('__local_fixture__', ['Keep']);
    final edited = digest(target);
    await expectLater(receiver.restore(key), throwsStateError);
    expect(digest(target), edited);
    await target.addDelegate('Local edit');
    await restartTarget();
    expect(target.getDelegates(), ['Local edit']);
    expect(target.findStoredTask('moved')!.dueDate, next);
  });

  test('an edit between pickers flags both immutable copies as old', () async {
    picker.afterFirstSave = () => source.addDelegate('New delegate');
    final saved = (await sender.savePair(key))!;
    expect(saved.changedDuringExport, isTrue);
    expect(picker.documents.first, equals(picker.documents.last));
    expect(source.getDelegates(), ['New delegate']);
    await receiver.restore(key);
    expect(target.getDelegates(), isEmpty);
    expect(source.getDelegates(), ['New delegate']);
  });

  test('restore refuses an occupied planner before installing photos',
      () async {
    await sender.savePair(key);
    await target.addTask(
        first, Task(id: 'local', task: 'Keep', dueDate: first));
    final before = digest(target);
    await expectLater(receiver.restore(key), throwsStateError);
    await restartTarget();
    expect(digest(target), before);
    expect(target.findStoredTask('local')!.task, 'Keep');
    expect(await attachments().exists(), isFalse);
    expect(await targetCache.list().isEmpty, isTrue);
  });

  test('cancellation, failed authentication and damage leave no imports',
      () async {
    final before = digest(target);
    final original = digest(source);
    picker.cancelSecondSave = true;
    expect(await sender.savePair(key), isNull);
    expect(picker.documents, hasLength(1));
    expect(await sourceCache.list().isEmpty, isTrue);
    picker.selection = null;
    expect(await receiver.restore(key), isNull);
    picker.selection = 0;
    await expectLater(
        receiver.restore(key.replaceFirst('0', 'f')), throwsFormatException);
    picker.documents.single['records.hive'] = [1, 2, 3];
    await expectLater(receiver.restore(key), throwsFormatException);
    expect(digest(target), before);
    expect(digest(source), original);
    expect(await attachments().exists(), isFalse);
    expect(await targetCache.list().isEmpty, isTrue);
  });

  test('startup rolls back a partial import before retrying the backup',
      () async {
    await sender.savePair(key);
    final empty = digest(target);
    const intent = '__recovery_import_intent_v1__';
    const date = '2024-03-01';
    const categories = '__meta_categories__';
    final db = box(target);
    final movedTasks = box(source).get(date)!;
    final existing = db.get(categories)!;
    // Model a stop after journal flush and two writes, before the final row.
    await db.put(intent, [
      [date, null, movedTasks],
      [
        categories,
        existing,
        ['Imported']
      ],
      ['2024-02-29', null, box(source).get('2024-02-29')!],
    ]);
    await db.flush();
    await db.putAll({
      date: movedTasks,
      categories: ['Imported'],
    });
    await db.flush();
    final pending = await targetCache.createTemp('momentum_transfer_');
    await File.fromUri(pending.uri.resolve('records.hive'))
        .writeAsString('partial');
    final other = await targetCache.createTemp('unrelated_');
    await PortableBackup.cleanInterrupted(targetCache);
    expect(await pending.exists(), isFalse);
    expect(await other.exists(), isTrue);
    await restartTarget();
    expect(digest(target), empty);
    expect(box(target).containsKey(intent), isFalse);
    expect((await receiver.restore(key))!.alreadyRestored, isFalse);
    await restartTarget();
    expect(target.findStoredTask('moved')!.steps!.last.parentId, 'parent');
    expect(target.findStoredTask('stays')!.dueDate, first);
    expect(box(target).containsKey(intent), isFalse);
  });
}
