import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:momentum/services/magic_local_model_native.dart';
import 'package:momentum/services/magic_local_model_types.dart';
import 'package:momentum/services/magic_model_tools.dart';
import 'package:momentum/services/magic_todo.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const modelPath = String.fromEnvironment('MOMENTUM_MAGIC_TEST_MODEL');
  late Directory storage;
  late MagicLocalModel model;
  setUpAll(() async {
    expect(modelPath, isNotEmpty, reason: 'Supply MOMENTUM_MAGIC_TEST_MODEL');
    storage = await Directory.systemTemp.createTemp('magic_native_');
    addTearDown(() => storage.delete(recursive: true));
    model = MagicLocalModel.withNativeTestStorage(
        File('${storage.path}${Platform.pathSeparator}magic-todo.gguf'));
    expect(model.runtimeAvailable, isTrue);
    expect(await model.importModel(selectedFile: XFile(modelPath)), isTrue);
  });

  testWidgets('native bridge rejects an unverified model fixture',
      (tester) async {
    final directory = await Directory.systemTemp.createTemp('magic_model_');
    addTearDown(() => directory.delete(recursive: true));
    final file = await File('${directory.path}/unverified.gguf')
        .writeAsString('Unverified integration fixture');
    final generation = model.start('Test',
        grammar: 'root ::= "test"', testModelPath: file.path);
    await expectLater(
      generation.result,
      throwsA(isA<MagicModelException>().having((error) => error.message,
          'message', contains('incomplete or corrupt'))),
    );
    await expectLater(model.importModel(selectedFile: XFile(file.path)),
        throwsA(isA<MagicModelException>()));
  });

  const cases = [
    (MagicTool.breakdown, 'Prepare a five-minute talk on container gardening'),
    (MagicTool.rewrite, 'Send me the USD 42 by Friday, okay?'),
    (MagicTool.tone, 'Can you send the files today?'),
    (MagicTool.explain, 'What is a checksum?'),
    (MagicTool.decide, 'Email\nVideo call'),
  ];
  for (final (tool, input) in cases) {
    testWidgets('local GGUF through Flutter bridge: ${tool.label}',
        (tester) async {
      final request = (
        title: input,
        notes: '',
        context: input,
        detail: MagicDetail.essentials,
        tool: tool,
      );
      final settings = MagicToolSettings(
        simplicity: 'Very simple',
        includeReply: tool == MagicTool.tone,
        background:
            tool == MagicTool.decide ? 'Two time zones, ten minutes' : '',
      );
      final clock = Stopwatch()..start();
      final generation = model.start(magicModelPrompt(request, settings),
          grammar: magicModelGrammar(request, settings));
      final output = await generation.result;
      final MagicSuggestion result;
      try {
        result = readMagicModelResult(output, request, settings);
      } on MagicModelException catch (error) {
        fail('${tool.label} failed for the synthetic fixture: $error\n$output');
      }
      debugPrint(
          'MAGIC_PERF ${tool.label} generation_ms=${clock.elapsedMilliseconds}');
      switch (tool) {
        case MagicTool.breakdown:
          expect(result.steps, hasLength(2));
          final work = result.steps
              .map((step) => '${step.name} ${step.description}')
              .join(' ')
              .toLowerCase();
          expect(work, matches(r'talk|present|outline|slide'));
        case MagicTool.rewrite:
          expect(result.text, isNot(input));
          expect(result.text, contains('42'));
          expect(result.text, contains('Friday'));
          expect(result.text.toLowerCase(), matches(r'send (?:me|.* to me)'));
        case MagicTool.tone:
          expect(result.text, contains('Missing context'));
          expect(result.text, contains('Draft reply'));
        case MagicTool.explain:
          expect(result.text, contains('Key terms'));
          expect(result.text, contains('Example'));
        case MagicTool.decide:
          expect(result.text, contains('Disadvantages'));
          expect(result.text, contains('Constraints and tradeoffs'));
        case MagicTool.estimate:
          fail('Estimate uses the planning range editor.');
      }
    });
  }
}
