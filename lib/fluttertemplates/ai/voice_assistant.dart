import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/offline_voice_service.dart';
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
  Future<void>? _pendingStart;
  int _recordingId = 0;
  String _language = '';
  String? _message;

  @override
  void initState() {
    super.initState();
    _capture = widget.capture;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) &&
        (_state == _RecordingState.listening ||
            _state == _RecordingState.preparing)) {
      unawaited(_cancel());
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
    final recordingId = ++_recordingId;
    _showState(_RecordingState.preparing);
    try {
      final capture = _capture ??= OfflineVoiceService();
      _pendingStart = capture.start();
      await _pendingStart;
      if (!mounted || recordingId != _recordingId) return;
      _showState(_RecordingState.listening);
      _limit =
          Timer(const Duration(seconds: OfflineVoiceService.maxSeconds), _stop);
    } catch (error) {
      if (mounted && recordingId == _recordingId) {
        _showState(_RecordingState.ready, message: _errorMessage(error));
      }
    } finally {
      _pendingStart = null;
    }
  }

  Future<void> _stop() async {
    if (_state != _RecordingState.listening) return;
    final recordingId = _recordingId;
    _limit?.cancel();
    _showState(_RecordingState.transcribing);
    String transcript;
    try {
      transcript = await _capture!.stopAndTranscribe(language: _language);
    } catch (error) {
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

  Future<void> _cancel() async {
    final recordingId = ++_recordingId;
    _limit?.cancel();
    _showState(_RecordingState.cancelling);
    var message = 'Recording cancelled. Tap the microphone to try again.';
    try {
      await _capture?.cancel();
    } catch (error) {
      message = _errorMessage(error);
    }
    await _pendingStart?.catchError((Object _) {});
    if (mounted && recordingId == _recordingId) {
      _showState(_RecordingState.ready, message: message);
    }
  }

  String _errorMessage(Object error) {
    if (error is StateError) return error.message;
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
    unawaited(_capture?.dispose().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ready = _state == _RecordingState.ready && widget.enabled;
    final listening = _state == _RecordingState.listening;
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
                Text(label, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
        if (_state != _RecordingState.ready && !listening)
          const LinearProgressIndicator(),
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
