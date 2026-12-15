import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';

class MagicModelException implements Exception {
  const MagicModelException(this.message);
  final String message;

  @override
  String toString() => message;
}

class MagicLocalModel {
  MagicLocalModel._();
  static final instance = MagicLocalModel._();

  static const _knownHashes = {
    '74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db',
    '6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e',
  };

  static DynamicLibrary _library() {
    if (Platform.isAndroid) {
      return DynamicLibrary.open('libmomentum_magic_llm.so');
    }
    if (Platform.isWindows) {
      final directory = File(Platform.resolvedExecutable).parent.path;
      // Tests or developer builds can point the Flutter engine at a built bridge.
      const override = String.fromEnvironment('MOMENTUM_MAGIC_LIBRARY');
      return DynamicLibrary.open(override.isNotEmpty
          ? override
          : '$directory\\momentum_magic_llm.dll');
    }
    throw UnsupportedError(
        'Local language generation requires Android or Windows.');
  }

  static const noRuntime = MagicModelException(
      'Local generation is unavailable in this build. Use a Momentum build with the offline language runtime.');
  static const noModel = MagicModelException(
      'Import a supported Qwen2.5 GGUF file to use local generation.');

  int _nextId = 0;
  bool _running = false;
  bool _importing = false;

  Future<File> _model() async {
    final storage = await getApplicationSupportDirectory();
    return File('${storage.path}${Platform.pathSeparator}magic-todo.gguf');
  }

  bool get runtimeAvailable {
    try {
      final library = _library();
      library.lookup<NativeFunction<Void Function(Int64)>>(
          'momentum_magic_cancel');
      library.lookup<Void>('momentum_magic_generate_v2');
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> importModel() async {
    if (!runtimeAvailable) throw noRuntime;
    if (_importing || _running) {
      throw const MagicModelException('Wait for the current model operation.');
    }
    _importing = true;
    File? partial;
    try {
      final selected = await openFile(acceptedTypeGroups: const [
        XTypeGroup(label: 'Qwen GGUF model', extensions: ['gguf']),
      ]);
      if (selected == null) return false;
      final bytes = await selected.length();
      if (bytes < 400000000 || bytes > 1200000000) {
        throw const MagicModelException(
            'Choose the supported Q4_K_M GGUF file.');
      }
      final target = await _model();
      await target.parent.create(recursive: true);
      partial = File('${target.path}.import');
      final sink = partial.openWrite();
      try {
        await sink.addStream(selected.openRead());
        await sink.flush();
      } finally {
        await sink.close();
      }
      final digest = await sha256.bind(partial.openRead()).first;
      if (!_knownHashes.contains(digest.toString())) {
        throw const MagicModelException(
            'This file does not match a supported Qwen2.5 Q4_K_M model.');
      }
      await partial.rename(target.path);
      return true;
    } on MagicModelException {
      rethrow;
    } catch (_) {
      throw const MagicModelException(
          'Could not import the model. Check the file and available storage.');
    } finally {
      try {
        if (partial != null && await partial.exists()) await partial.delete();
      } finally {
        _importing = false;
      }
    }
  }

  LocalMagicGeneration start(String prompt,
      {required String grammar, String? testModelPath}) {
    if (!runtimeAvailable) throw noRuntime;
    if (_running || _importing) {
      throw const MagicModelException(
          'Wait for the current model operation before retrying.');
    }
    _running = true;
    final id = ++_nextId;
    var cancelled = false;
    void cancel() {
      cancelled = true;
      _library().lookupFunction<Void Function(Int64), void Function(int)>(
          'momentum_magic_cancel')(id);
    }

    Future<String> run() async {
      try {
        final model =
            testModelPath == null ? await _model() : File(testModelPath);
        if (!await model.exists()) throw noModel;
        if (cancelled) throw const MagicModelException('Generation cancelled.');
        return await _runWorker((model.path, prompt, grammar, id));
      } finally {
        _running = false;
      }
    }

    return LocalMagicGeneration(
      run().timeout(const Duration(minutes: 2), onTimeout: () {
        cancel();
        throw const MagicModelException(
            'Local generation timed out. Try shorter input.');
      }),
      cancel,
    );
  }
}

class LocalMagicGeneration {
  const LocalMagicGeneration(this.result, this.cancel);

  final Future<String> result;
  final void Function() cancel;
}

Future<String> _runWorker((String, String, String, int) request) =>
    Isolate.run(() => _generateNative(request));

String _generateNative((String, String, String, int) request) {
  final (path, prompt, grammar, id) = request;
  final generate = MagicLocalModel._library().lookupFunction<
      Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Int64,
          Pointer<Uint8>, Int32),
      int Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, int,
          Pointer<Uint8>, int)>('momentum_magic_generate_v2');
  const capacity = 32768;
  final pathPointer = path.toNativeUtf8();
  final promptPointer = prompt.toNativeUtf8();
  final grammarPointer = grammar.toNativeUtf8();
  final output = calloc<Uint8>(capacity);
  try {
    final size = generate(
        pathPointer, promptPointer, grammarPointer, id, output, capacity);
    if (size > 0 && size < capacity) {
      return utf8.decode(output.asTypedList(size));
    }
    throw MagicModelException(switch (size) {
      -2 => 'Generation cancelled.',
      -3 =>
        'The model could not be loaded. Check available memory or re-import the model.',
      -4 => 'This input exceeds the model context. Try a shorter passage.',
      _ => 'The model could not generate a result. Try again.',
    });
  } finally {
    malloc.free(pathPointer);
    malloc.free(promptPointer);
    malloc.free(grammarPointer);
    calloc.free(output);
  }
}
