import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/services/durable_image_store.dart';

void main() {
  late Directory root;
  late DurableImageStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('momentum_attachment_');
    store = DurableImageStore('${root.path}/tasksbox.hive');
  });

  tearDown(() => root.delete(recursive: true));

  test('missing and empty originals have distinct recovery outcomes', () async {
    final source = File('${root.path}/picked');
    await expectLater(
        store.persistPickedImage(source.path),
        throwsA(isA<FileSystemException>().having((e) => e.message, 'message',
            'This image file is missing. Choose it again.')));
    await source.create();
    await expectLater(
        store.persistPickedImage(source.path),
        throwsA(isA<FileSystemException>().having((e) => e.message, 'message',
            'This image file is empty. Choose another image.')));
    expect(await source.exists(), isTrue);
    expect(await store.directory.list().toList(), isEmpty);
  });

  test('attachment directory failure preserves input and permits retry',
      () async {
    final source = await File('${root.path}/picked').writeAsBytes([8, 3, 9]);
    final obstruction =
        await File(store.directory.path).writeAsString('fixture');
    await expectLater(store.persistPickedImage(source.path),
        throwsA(isA<FileSystemException>()));
    expect(await source.readAsBytes(), [8, 3, 9]);
    expect(await obstruction.readAsString(), 'fixture');

    await obstruction.delete();
    final destination = await store.persistPickedImage(source.path);
    expect(await File(destination).readAsBytes(), [8, 3, 9]);
    expect(await store.persistPickedImage(source.path), destination);
    expect(await store.directory.list().length, 1);
  });

  test('a mislabeled managed attachment keeps its reference until verified',
      () async {
    // SHA-256 of the three bytes for "abc", the fixture's intended contents.
    const digest =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    final oldDirectory =
        await Directory('${root.path}/old/attachments').create(recursive: true);
    final original = File('${oldDirectory.path}/$digest');
    await original.writeAsString('abd');
    final managed = File('${store.directory.path}/$digest');
    final profile = List<Object?>.filled(8, null)..[7] = original.path;

    expect(await store.recoverProfile(profile), isNull);
    expect(profile[7], original.path);
    expect(store.unavailableCount, 1);
    expect(await managed.exists(), isFalse);
    expect(await original.readAsString(), 'abd');

    await original.writeAsString('abc');
    final reopened = DurableImageStore('${root.path}/tasksbox.hive');
    final recovered = await reopened.recoverProfile(profile);
    expect(recovered, isNotNull);
    expect(recovered!.take(7), profile.take(7));
    expect(File(recovered[7] as String).uri, managed.uri);
    expect(await managed.readAsBytes(), [97, 98, 99]);
    expect(await original.readAsBytes(), [97, 98, 99]);
    expect(reopened.unavailableCount, 0);
  });

  test('a corrupt destination is left intact after a verified source retry',
      () async {
    final source = await File('${root.path}/picked').writeAsBytes([8, 3, 9]);
    final destination = File(await store.persistPickedImage(source.path));
    await destination.writeAsBytes([9, 3, 8]);
    await expectLater(
      store.persistPickedImage(source.path),
      throwsA(isA<AttachmentCopyException>().having(
          (error) => error.issue, 'issue', AttachmentIssue.verification)),
    );
    expect(await source.readAsBytes(), [8, 3, 9]);
    expect(await destination.readAsBytes(), [9, 3, 8]);
    expect(await store.directory.list().map((entry) => entry.path).toList(),
        [destination.path]);
  });
}
