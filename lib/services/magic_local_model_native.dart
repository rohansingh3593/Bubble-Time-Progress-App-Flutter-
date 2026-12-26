import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';

import 'magic_local_model_types.dart';
import 'local_recovery.dart';
import 'recovery_diagnostics.dart';

class MagicLocalModel {
  MagicLocalModel._({File? storage})
      : _modelOverride = storage,
        _hasTestWorker = false,
        _worker = _runWorker,
        _cancelWorker = _cancelNative,
        _deadline = const Duration(minutes: 2);

  @visibleForTesting
  MagicLocalModel.withRuntime({
    required File model,
    required Future<String> Function((String, String, String, int)) worker,
    required void Function(int) cancel,
    Duration timeout = const Duration(minutes: 2),
  })  : _modelOverride = model,
        _hasTestWorker = true,
        _worker = worker,
        _cancelWorker = cancel,
        _deadline = timeout;

  @visibleForTesting
  MagicLocalModel.withNativeTestStorage(File storage)
      : this._(storage: storage);

  static final instance = MagicLocalModel._();
  final File? _modelOverride;
  final bool _hasTestWorker;
  final Future<String> Function((String, String, String, int)) _worker;
  final void Function(int) _cancelWorker;
  final Duration _deadline;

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
      'Local generation is unavailable in this build. Use a Momentum build with the offline language runtime.',
      canRetry: false);
  static const noModel = MagicModelException(
      'Import a supported Qwen2.5 GGUF file to use local generation.',
      canRetry: false);
  static const _corruptModel = MagicModelException(
      'The local language model is incomplete or corrupt. Import a verified Qwen2.5 Q4_K_M GGUF file.',
      canRetry: false);
  static const _cancelled = MagicModelException('Generation cancelled.');

  int _nextId = 0;
  bool _running = false;
  bool _importing = false;
  (String, int, DateTime)? _verifiedModel;

  Future<File> _model() async {
    if (_modelOverride case final model?) return model;
    final storage = await getApplicationSupportDirectory();
    return File('${storage.path}${Platform.pathSeparator}magic-todo.gguf');
  }

  bool get runtimeAvailable {
    if (_hasTestWorker) return true;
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

  Future<bool> importModel({XFile? selectedFile}) async {
    if (!runtimeAvailable) throw noRuntime;
    if (_importing || _running) {
      throw const MagicModelException('Wait for the current model operation.');
    }
    _importing = true;
    File? partial;
    try {
      final selected = selectedFile ??
          await openFile(acceptedTypeGroups: const [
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
      final output = await partial.open(mode: FileMode.write);
      final elapsed = Stopwatch()..start();
      var copied = 0;
      final Stream<List<int>> chunks = selected
          .openRead()
          .timeout(const Duration(seconds: 30))
          .asyncMap((chunk) async {
        copied += chunk.length;
        if (copied > bytes || elapsed.elapsed > const Duration(minutes: 5)) {
          throw const MagicModelException(
              'The model copy could not finish. Copy the GGUF file to this device and import it again.');
        }
        await output.writeFrom(chunk);
        return chunk;
      });
      final Digest digest;
      try {
        digest = await sha256.bind(chunks).first;
        await output.flush();
      } finally {
        await output.close();
      }
      if (copied != bytes || !_knownHashes.contains(digest.toString())) {
        throw _corruptModel;
      }
      await partial.rename(target.path);
      _verifiedModel = null;
      return true;
    } on MagicModelException {
      rethrow;
    } on TimeoutException {
      throw const MagicModelException(
          'Reading the model timed out. Copy the GGUF file to this device and try again.');
    } catch (error) {
      throw MagicModelException(isStorageFull(error)
          ? storageFullMessage
          : 'Could not import the model. Check the file and available storage.');
    } finally {
      try {
        if (partial != null && await partial.exists()) await partial.delete();
      } catch (_) {
        // The next import overwrites the staging file.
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
    final interruption = Completer<String>();
    var cancelled = false;
    void interrupt(MagicModelException reason) {
      if (cancelled) return;
      cancelled = true;
      interruption.completeError(reason);
      try {
        _cancelWorker(id);
      } catch (_) {
        // The worker retains the operation lock until its native call exits.
      }
    }

    var deadline = Timer(const Duration(minutes: 5), () {
      interrupt(const MagicModelException(
          'Checking the local model timed out. Re-import the model and try again.'));
    });
    Future<String> run() async {
      try {
        final model =
            testModelPath == null ? await _model() : File(testModelPath);
        if (!await model.exists()) throw noModel;
        // Only the injected test worker can run with an unverified fixture.
        if (testModelPath == null || !_hasTestWorker) {
          final stat = await model.stat();
          final stamp = (model.path, stat.size, stat.modified);
          if (stamp != _verifiedModel) {
            if (stat.size < 400000000 || stat.size > 1200000000) {
              throw _corruptModel;
            }
            final digest = await sha256
                .bind(model.openRead().map((bytes) {
                  if (cancelled) throw _cancelled;
                  return bytes;
                }))
                .first;
            if (!_knownHashes.contains(digest.toString())) throw _corruptModel;
            _verifiedModel = stamp;
          }
        }
        if (cancelled) throw _cancelled;
        deadline.cancel();
        deadline = Timer(_deadline, () {
          const error = MagicModelException(
              'Local generation timed out. Try shorter input.');
          recordRecoveryFailure('magic.native.inference', error, null,
              category: 'timeout');
          interrupt(error);
        });
        try {
          return await _worker((model.path, prompt, grammar, id));
        } catch (error, stackTrace) {
          if (!cancelled) {
            recordRecoveryFailure('magic.native.inference', error, stackTrace,
                category: 'worker_failed');
          }
          rethrow;
        }
      } on MagicModelException {
        rethrow;
      } catch (_) {
        throw const MagicModelException(
            'The offline model could not run. Close other apps or re-import the model, then try again.');
      } finally {
        _running = false;
      }
    }

    final result = Future.any([run(), interruption.future])
        .whenComplete(() => deadline.cancel());
    return LocalMagicGeneration(result, () => interrupt(_cancelled));
  }
}

void _cancelNative(int id) => MagicLocalModel._library()
    .lookupFunction<Void Function(Int64), void Function(int)>(
        'momentum_magic_cancel')(id);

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
      try {
        return utf8.decode(output.asTypedList(size));
      } on FormatException {
        throw const MagicModelException(
            'The local model returned unreadable text. Try again with shorter input.');
      }
    }
    throw MagicModelException(switch (size) {
      -2 => 'Generation cancelled.',
      -3 =>
        'The model could not be loaded. Check available memory or re-import the model.',
      -4 => 'This input exceeds the model context. Try a shorter passage.',
      0 =>
        'The local model returned an empty result. Try again with clearer input.',
      _ => 'The model could not generate a result. Try again.',
    });
  } finally {
    malloc.free(pathPointer);
    malloc.free(promptPointer);
    malloc.free(grammarPointer);
    calloc.free(output);
  }
}
