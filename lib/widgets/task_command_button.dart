import 'package:material_ui/material_ui.dart';

import '../screens/voice_tasks_screen.dart';
import '../services/hive_service.dart';
import '../services/offline_voice_service.dart';

class TaskCommandButton extends StatelessWidget {
  const TaskCommandButton({super.key, required this.service});

  final HiveService service;

  @override
  Widget build(BuildContext context) {
    final recordingSupported = OfflineVoiceService.recordingSupported;
    return IconButton(
      tooltip: recordingSupported ? 'Add by voice' : 'Type a command',
      icon: Icon(recordingSupported
          ? Icons.mic_none_outlined
          : Icons.keyboard_outlined),
      onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => VoiceTasksScreen(hiveService: service),
      )),
    );
  }
}
