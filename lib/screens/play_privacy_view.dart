import 'package:flutter/services.dart' show MethodChannel;
import 'package:material_ui/material_ui.dart';

class PlayPrivacyView extends StatelessWidget {
  const PlayPrivacyView({
    super.key,
    this.publisher = const String.fromEnvironment('MOMENTUM_PUBLISHER'),
    this.supportEmail = const String.fromEnvironment('MOMENTUM_SUPPORT_EMAIL'),
    this.policyUrl = const String.fromEnvironment('MOMENTUM_PRIVACY_URL'),
  });

  final String publisher;
  final String supportEmail;
  final String policyUrl;

  static const _browser = MethodChannel('momentum/policy');

  bool get _hasLink {
    final uri = Uri.tryParse(policyUrl);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
  }

  Future<void> _open(BuildContext context) async {
    try {
      if (await _browser.invokeMethod<bool>('open', policyUrl) == true) {
        return;
      }
    } catch (_) {
      // The complete policy stays available even without a browser.
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Could not open the browser.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Privacy policy')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Momentum on Google Play', style: text.titleLarge),
                      if (publisher.trim().isNotEmpty)
                        Text('Published by $publisher'),
                      const SizedBox(height: 12),
                      const Text(
                        'You can use this planner offline without an account. '
                        'The Google Play edition does not run Local Web or '
                        'send planner records to the publisher. We do not '
                        'sell your information or use it for advertising.',
                      ),
                      ..._section(
                        context,
                        'What stays in app storage',
                        'Momentum saves your profile, preferences, tasks, '
                            'journal, daily notes, mood, water and energy logs, '
                            'timers, goals and reward balances to show your '
                            'plans and calculate progress on this device.',
                      ),
                      ..._section(
                        context,
                        'Voice and photos',
                        'When you start voice input, Momentum uses the '
                            'microphone and transcribes speech in memory on '
                            'your device. It does not keep the audio recording. '
                            'Text you save becomes part of your planner. You '
                            'can type instead. Photos you choose or capture '
                            'are copied into private app storage. You can '
                            'manage permissions in Android settings.',
                      ),
                      ..._section(
                        context,
                        'Backups and sharing',
                        'Depending on your settings, Android may back up or '
                            'transfer your database and attachments to another '
                            'device. Review Android backup settings to control '
                            'these copies. Encrypted Momentum backups go to '
                            'locations you choose. Keep your key separate. '
                            'Checklist exports are readable files. The apps or '
                            'storage providers you choose can handle those '
                            'files according to their own policies.',
                      ),
                      ..._section(
                        context,
                        'Retention and control',
                        'Use the planner to edit or delete entries. Private '
                            'app storage can retain local recovery copies and '
                            'attachments after an edit. Removing the app can '
                            'erase local data. Verify your backup before moving '
                            'devices. Manage exported files and Android backups '
                            'separately. The publisher cannot recover your key.',
                      ),
                      if (supportEmail.trim().isNotEmpty) ...[
                        const SizedBox(height: 16),
                        Text('Privacy questions', style: text.titleMedium),
                        SelectableText(supportEmail),
                      ],
                      if (_hasLink) ...[
                        const SizedBox(height: 16),
                        const Text(
                          'Opening the online policy connects your browser '
                          'to the publisher’s website.',
                        ),
                        OutlinedButton(
                          onPressed: () => _open(context),
                          child: const Text('Open policy in browser'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _section(BuildContext context, String title, String body) => [
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        const SizedBox(height: 4),
        Text(body),
      ];
}
