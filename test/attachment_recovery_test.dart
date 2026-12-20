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
}
