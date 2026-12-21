import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/offline_voice_service.dart';
import '../../services/recovery_diagnostics.dart';
import '../../widgets/voice_listening_indicator.dart';

enum _RecordingState { ready, preparing, listening, transcribing, cancelling }

/// Flutter Templates' voice control connected to the app's offline recorder.
class VoiceAssistant extends StatefulWidget {
  const VoiceAssistant({
    super.key,
    required this.onTranscript,
    required this.onBusyChanged,
    this.capture,
    this.enabled = true,
  });

  final ValueChanged<String> onTranscript;
  final ValueChanged<bool> onBusyChanged;
  final VoiceCapture? capture;
  final bool enabled;

  @override
  State<VoiceAssistant> createState() => _VoiceAssistantState();
}

class _VoiceAssistantState extends State<VoiceAssistant>
    with WidgetsBindingObserver {
  VoiceCapture? _capture;
  _RecordingState _state = _RecordingState.ready;
  Timer? _limit;
  bool _captureNeedsReset = false;
  int _recordingId = 0;
  String _language = '';
  String? _message;

  @override
  void initState() {
    super.initState();
    _capture = widget.capture;
    _observeCapture();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) &&
        (_state == _RecordingState.listening ||
            _state == _RecordingState.preparing ||
            _state == _RecordingState.transcribing)) {
      unawaited(_cancel(
          message:
              'Voice input stopped when Momentum left the foreground. Try again or type your command.'));
    }
  }

  void _observeCapture() {
    if (_capture case final OfflineVoiceService capture) {
      capture.interrupted.addListener(_onInterruption);
    }
  }

  void _onInterruption() {
    if (_capture case final OfflineVoiceService capture
        when capture.interrupted.value && _state == _RecordingState.listening) {
      unawaited(_cancel(
          message:
              'The microphone was interrupted. Try again or type your command.'));
    }
  }

  void _showState(_RecordingState state, {String? message}) {
    final wasBusy = _state != _RecordingState.ready;
    setState(() {
      _state = state;
      _message = message;
    });
    final busy = state != _RecordingState.ready;
    if (wasBusy != busy) widget.onBusyChanged(busy);
  }

  Future<void> _start() async {
    if (_state != _RecordingState.ready ||
        !widget.enabled ||
        _captureNeedsReset) {
      return;
    }
    final recordingId = ++_recordingId;
    _showState(_RecordingState.preparing);
    try {
      if (_capture == null) {
        _capture = OfflineVoiceService();
        _observeCapture();
      }
      await _capture!.start().timeout(const Duration(seconds: 60));
      if (!mounted || recordingId != _recordingId) return;
      _showState(_RecordingState.listening);
      _limit =
          Timer(const Duration(seconds: OfflineVoiceService.maxSeconds), _stop);
    } on TimeoutException catch (error, stackTrace) {
      recordRecoveryFailure('voice.prepare', error, stackTrace,
          category: 'timeout');
      if (mounted && recordingId == _recordingId) {
        await _cancel(
            message:
                'Microphone setup timed out. Try again or type your command.');
      }
    } catch (error, stackTrace) {
      recordRecoveryFailure('voice.prepare', error, stackTrace);
      if (mounted && recordingId == _recordingId) {
        _showState(_RecordingState.ready, message: _errorMessage(error));
      }
    }
  }

  Future<void> _stop() async {
    if (_state != _RecordingState.listening) return;
    final recordingId = _recordingId;
    _limit?.cancel();
    _showState(_RecordingState.transcribing);
    String transcript;
    try {
      transcript = await _capture!
          .stopAndTranscribe(language: _language)
          .timeout(const Duration(seconds: 50));
    } on TimeoutException catch (error, stackTrace) {
      recordRecoveryFailure('voice.transcribe', error, stackTrace,
          category: 'timeout');
      if (mounted && recordingId == _recordingId) {
        await _cancel(
            message:
                'Transcription timed out. Try a shorter recording or type your command.');
      }
      return;
    } catch (error, stackTrace) {
      recordRecoveryFailure('voice.transcribe', error, stackTrace);
      if (mounted && recordingId == _recordingId) {
        _showState(_RecordingState.ready, message: _errorMessage(error));
      }
      return;
    }
    if (!mounted || recordingId != _recordingId) return;
    if (transcript.trim().isEmpty) {
      _showState(_RecordingState.ready,
          message: 'No clear speech detected. Try again or type your command.');
      return;
    }
    _showState(_RecordingState.ready);
    widget.onTranscript(transcript);
  }

  Future<void> _cancel({String? message}) async {
    if (_state == _RecordingState.ready ||
        _state == _RecordingState.cancelling) {
      return;
    }
    final recordingId = ++_recordingId;
    _limit?.cancel();
    _showState(_RecordingState.cancelling);
    var feedback =
        message ?? 'Recording cancelled. Tap the microphone to try again.';
    try {
      await _capture?.cancel().timeout(const Duration(seconds: 5));
    } catch (error, stackTrace) {
      recordRecoveryFailure('voice.cancel', error, stackTrace);
      if (mounted) _captureNeedsReset = true;
      feedback =
          'The microphone could not reset. Close voice input or type your command.';
    } finally {
      if (mounted && recordingId == _recordingId) {
        _showState(_RecordingState.ready, message: feedback);
      }
    }
  }

  String _errorMessage(Object error) {
    if (error is VoiceCaptureFailure) return error.message;
    if (error is UnsupportedError) {
      return 'Offline recording is available on Android and Windows. '
          'You can type a command here.';
    }
    return 'Voice input could not finish. Check microphone access and the '
        'offline model, or type your command.';
  }

  @override
  void dispose() {
    _recordingId++;
    _limit?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (_capture case final capture?) {
      if (capture is OfflineVoiceService) {
        capture.interrupted.removeListener(_onInterruption);
      }
      unawaited(_disposeCapture(capture));
    }
    super.dispose();
  }

  Future<void> _disposeCapture(VoiceCapture capture) async {
    try {
      await capture.dispose();
    } catch (error, stackTrace) {
      recordRecoveryFailure('voice.dispose', error, stackTrace);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.capture == null && !OfflineVoiceService.recordingSupported) {
      return const Text(
          'Offline recording is available on Android and Windows. Type your command below.');
    }
    final scheme = Theme.of(context).colorScheme;
    final ready = _state == _RecordingState.ready &&
        widget.enabled &&
        !_captureNeedsReset;
    final listening = _state == _RecordingState.listening;
    final working = _state != _RecordingState.ready && !listening;
    final label = switch (_state) {
      _RecordingState.ready => 'Record a command',
      _RecordingState.preparing => 'Preparing offline voice…',
      _RecordingState.listening => 'Stop recording (maximum 30 seconds)',
      _RecordingState.transcribing => 'Transcribing on this device…',
      _RecordingState.cancelling => 'Cancelling recording…',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          initialValue: _language,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Speech language'),
          items: const [
            DropdownMenuItem(value: '', child: Text('Hindi + English (auto)')),
            DropdownMenuItem(value: 'hi', child: Text('Hindi')),
            DropdownMenuItem(value: 'en', child: Text('English')),
          ],
          onChanged:
              ready ? (value) => setState(() => _language = value ?? '') : null,
        ),
        const SizedBox(height: 12),
        Center(
          child: TextButton(
            onPressed: listening
                ? _stop
                : ready
                    ? _start
                    : null,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 32,
                  backgroundColor: listening
                      ? scheme.primary
                      : scheme.surfaceContainerHighest,
                  foregroundColor:
                      listening ? scheme.onPrimary : scheme.onSurface,
                  child: Icon(listening ? Icons.stop : Icons.mic, size: 30),
                ),
                const SizedBox(height: 8),
                Semantics(
                  liveRegion: working,
                  child: Text(label, textAlign: TextAlign.center),
                ),
              ],
            ),
          ),
        ),
        if (working && !MediaQuery.disableAnimationsOf(context))
          const ExcludeSemantics(child: LinearProgressIndicator()),
        if (_state == _RecordingState.preparing ||
            _state == _RecordingState.transcribing)
          TextButton(
              onPressed: _cancel, child: const Text('Cancel voice input')),
        if (listening) ...[
          VoiceListeningIndicator(
            level: _capture!.level,
            maxSeconds: OfflineVoiceService.maxSeconds,
          ),
          TextButton(
            onPressed: _cancel,
            child: const Text('Cancel recording'),
          ),
        ],
        if (_message case final message?)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(message, style: TextStyle(color: scheme.onSurface)),
            ),
          ),
      ],
    );
  }
}
