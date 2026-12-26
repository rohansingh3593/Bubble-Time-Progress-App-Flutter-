import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/offline_voice_service.dart';
import '../../services/local_recovery.dart';
import '../../services/recovery_diagnostics.dart';
import '../../widgets/voice_listening_indicator.dart';

enum _DictationOperation { preparing, transcribing }

Future<String?> showMagicDictation(BuildContext context,
        {VoiceCapture? capture}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _MagicDictationDialog(capture: capture),
    );

class _MagicDictationDialog extends StatefulWidget {
  const _MagicDictationDialog({this.capture});

  final VoiceCapture? capture;

  @override
  State<_MagicDictationDialog> createState() => _MagicDictationDialogState();
}

class _MagicDictationDialogState extends State<_MagicDictationDialog>
    with WidgetsBindingObserver {
  late final VoiceCapture _voice = widget.capture ?? OfflineVoiceService();
  Timer? _limit;
  bool _recording = false;
  _DictationOperation? _operation;
  bool get _busy => _operation != null;
  bool _needsClose = false;
  bool _cleaningUp = false;
  String? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_voice case final OfflineVoiceService offline) {
      offline.interrupted.addListener(_captureInterrupted);
    }
  }

  @override
  void dispose() {
    _limit?.cancel();
    _request++;
    WidgetsBinding.instance.removeObserver(this);
    if (_voice case final OfflineVoiceService offline) {
      offline.interrupted.removeListener(_captureInterrupted);
    }
    unawaited(_disposeCapture());
    super.dispose();
  }

  Future<void> _disposeCapture() async {
    try {
      await _voice.dispose();
    } catch (error, stackTrace) {
      recordRecoveryFailure('dictation.dispose', error, stackTrace);
    }
  }

  void _captureInterrupted() {
    if (_voice case final OfflineVoiceService offline
        when offline.interrupted.value && _recording) {
      unawaited(_interrupt(
          'The microphone was interrupted. Record again or type your input.'));
    }
  }

  Future<void> _interrupt(String message) async {
    _request++;
    _limit?.cancel();
    setState(() {
      _recording = false;
      _operation = null;
      _cleaningUp = true;
      _error = message;
    });
    try {
      await _voice.cancel().timeout(const Duration(seconds: 5));
    } catch (error, stackTrace) {
      recordRecoveryFailure('dictation.interrupt', error, stackTrace);
      if (mounted) {
        setState(() {
          _needsClose = true;
          _error =
              'The microphone could not reset. Close this dialog and type your input.';
        });
      }
    } finally {
      if (mounted) setState(() => _cleaningUp = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((_recording || _busy) &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden ||
            state == AppLifecycleState.detached)) {
      unawaited(_interrupt(
          'Recording or transcription was interrupted when Momentum left the foreground. Record again or type your input.'));
    }
  }

  Future<void> _toggle() async {
    if (_busy || _needsClose || _cleaningUp) return;
    final request = ++_request;
    setState(() {
      _operation = _recording
          ? _DictationOperation.transcribing
          : _DictationOperation.preparing;
      _error = null;
    });
    try {
      if (_recording) {
        _limit?.cancel();
        setState(() => _recording = false);
        final text = await _voice
            .stopAndTranscribe()
            .timeout(const Duration(seconds: 50));
        if (!mounted ||
            request != _request ||
            ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        if (text.trim().isEmpty) {
          setState(() =>
              _error = 'No speech detected. Try again or type your input.');
        } else {
          Navigator.pop(context, text);
        }
      } else {
        await _voice.start().timeout(const Duration(seconds: 60));
        if (!mounted ||
            request != _request ||
            ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        setState(() => _recording = true);
        _limit = Timer(
            const Duration(seconds: OfflineVoiceService.maxSeconds), _toggle);
      }
    } on TimeoutException catch (error, stackTrace) {
      recordRecoveryFailure('dictation.capture', error, stackTrace,
          category: 'timeout');
      if (mounted && request == _request) {
        setState(() => _needsClose = true);
        await _interrupt(
            'Voice input timed out. Close this dialog and type your input, or reopen it to record again.');
      }
    } catch (error, stackTrace) {
      recordRecoveryFailure('dictation.capture', error, stackTrace);
      if (mounted && request == _request) {
        setState(() => _error = error is VoiceCaptureFailure
            ? error.message
            : localWriteMessage(error,
                'Could not use the microphone. Check access in device settings or type your input.'));
      }
    } finally {
      if (mounted && request == _request) setState(() => _operation = null);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Dictate input'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_recording)
                VoiceListeningIndicator(
                  level: _voice.level,
                  maxSeconds: OfflineVoiceService.maxSeconds,
                )
              else
                Semantics(
                  liveRegion: _busy || _error != null,
                  child: Text(_error ??
                      switch (_operation) {
                        _DictationOperation.preparing =>
                          'Preparing offline voice…',
                        _DictationOperation.transcribing =>
                          'Transcribing on this device…',
                        null => 'Record up to 30 seconds.',
                      }),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: _busy || _cleaningUp || _needsClose ? null : _toggle,
            child: Text(_recording ? 'Stop and transcribe' : 'Record'),
          ),
        ],
      );
}
