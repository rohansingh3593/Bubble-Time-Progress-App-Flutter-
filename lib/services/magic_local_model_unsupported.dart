import 'magic_local_model_types.dart';

class MagicLocalModel {
  MagicLocalModel._();
  static final instance = MagicLocalModel._();

  static const noRuntime = MagicModelException(
      'Local generation is unavailable in the browser. Use Momentum on Android or Windows with the offline language runtime.',
      canRetry: false);

  bool get runtimeAvailable => false;

  Future<bool> importModel() async => throw noRuntime;

  LocalMagicGeneration start(String prompt,
          {required String grammar, String? testModelPath}) =>
      throw noRuntime;
}
