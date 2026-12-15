import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/offline_voice_service.dart';
import '../../widgets/voice_listening_indicator.dart';

Future<String?> showMagicDictation(BuildContext context) => showDialog<String>(
      context: context,
      builder: (_) => const _MagicDictationDialog(),
    );

class _MagicDictationDialog extends StatefulWidget {
  const _MagicDictationDialog();

  @override
  State<_MagicDictationDialog> createState() => _MagicDictationDialogState();
}

class _MagicDictationDialogState extends State<_MagicDictationDialog>
    with WidgetsBindingObserver {
  final _voice = OfflineVoiceService();
  Timer? _limit;
  bool _recording = false;
  bool _busy = false;
  String? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _limit?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_voice.dispose());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _request++;
      _limit?.cancel();
      unawaited(_voice.cancel());
      setState(() {
        _recording = false;
        _busy = false;
      });
    }
  }

  Future<void> _toggle() async {
    if (_busy) return;
    final request = ++_request;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_recording) {
        _limit?.cancel();
        setState(() => _recording = false);
        final text = await _voice.stopAndTranscribe();
        if (!mounted || request != _request) return;
        if (text.trim().isEmpty) {
          setState(() =>
              _error = 'No speech detected. Try again or type your input.');
        } else {
          Navigator.pop(context, text);
        }
      } else {
        await _voice.start();
        if (!mounted || request != _request) return;
        setState(() => _recording = true);
        _limit = Timer(
            const Duration(seconds: OfflineVoiceService.maxSeconds), _toggle);
      }
    } catch (_) {
      if (mounted && request == _request) {
        setState(() => _error =
            'Could not transcribe. Check microphone access or type your input.');
      }
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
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
                Text(_error ??
                    (_busy
                        ? 'Processing on this device…'
                        : 'Record up to 30 seconds.')),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: _busy ? null : _toggle,
            child: Text(_recording ? 'Stop and transcribe' : 'Record'),
          ),
        ],
      );
}
