import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentum/services/magic_local_model_types.dart';
import 'package:momentum/services/magic_local_model_unsupported.dart';

void main() {
  test('browser fallback directs users to native Magic Todo without retry',
      () async {
    final model = MagicLocalModel.instance;
    final unavailable = isA<MagicModelException>()
        .having((error) => error.canRetry, 'canRetry', isFalse)
        .having((error) => error.message, 'message', contains('browser'))
        .having((error) => error.message, 'native options',
            contains('Android or Windows'));

    expect(model.runtimeAvailable, isFalse);
    await expectLater(
      model.importModel(
          selectedFile: XFile.fromData(Uint8List(4), name: 'model.gguf')),
      throwsA(unavailable),
    );
    expect(() => model.start('Plan the next task', grammar: ''),
        throwsA(unavailable));
  });
}
