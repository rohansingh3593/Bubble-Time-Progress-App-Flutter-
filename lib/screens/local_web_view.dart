import 'package:material_ui/material_ui.dart';

import '../services/local_web_controller.dart';

class LocalWebView extends StatelessWidget {
  const LocalWebView({super.key, required this.controller});

  final LocalWebController controller;

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Local Web'),
            bottom: const TabBar(
              tabs: [Tab(text: 'Connect'), Tab(text: 'Instructions')],
            ),
          ),
          body: TabBarView(
            children: [
              _buildConnection(context),
              const _LocalWebInstructions(),
            ],
          ),
        ),
      );

  Widget _buildConnection(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final url = controller.url;
        final peer = controller.peer;
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Icon(Icons.devices_outlined,
                              size: 36, color: theme.colorScheme.primary),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          peer != null
                              ? 'Laptop connected'
                              : url == null
                                  ? 'Plan on your laptop'
                                  : 'Pair your laptop',
                          style: theme.textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 12),
                        if (!controller.allowed)
                          const Text(
                              'Local Web needs a local-only build and an unlinked task database with no pending cloud changes. Your existing data is unchanged.')
                        else ...[
                          if (url == null) ...[
                            const Text(
                                'The laptop can see and edit your planner, daily trackers, daily notes and focus timer. It also sees your first name and progress totals. Journal entries stay on this phone.'),
                            const SizedBox(height: 12),
                            const Text(
                                'Use a trusted network only. This connection uses unencrypted HTTP.'),
                            const SizedBox(height: 16),
                            if (controller.message case final message?)
                              Semantics(liveRegion: true, child: Text(message)),
                            if (controller.choices.isNotEmpty) ...[
                              const Text(
                                  'Choose the network your laptop is using.'),
                              for (final network in controller.choices)
                                OutlinedButton(
                                  onPressed: () => controller.start(network),
                                  child: Text(
                                      '${network.name} · ${network.ip.address}'),
                                ),
                            ] else ...[
                              const SizedBox(height: 8),
                              FilledButton.icon(
                                onPressed: controller.busy
                                    ? null
                                    : () => controller.start(),
                                icon: const Icon(Icons.wifi),
                                label: Text(controller.busy
                                    ? 'Starting…'
                                    : 'Start Local Web'),
                              ),
                            ],
                          ] else ...[
                            if (peer == null) ...[
                              if (controller.usingAdb) ...[
                                const Text(
                                    '1. Look for the pairing page in your computer’s default browser.'),
                                const SizedBox(height: 8),
                                const Text(
                                    'If it does not open, double-click Local-Web.cmd in the project folder on Windows.'),
                              ] else
                                const Text(
                                    '1. Open this address in your laptop browser.'),
                              const SizedBox(height: 8),
                              SelectableText(url,
                                  style: theme.textTheme.titleMedium),
                              const SizedBox(height: 20),
                              const Text(
                                  '2. Enter this one-time code within 5 minutes.'),
                              const SizedBox(height: 8),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(controller.code ?? '',
                                    style: theme.textTheme.headlineLarge
                                        ?.copyWith(
                                            letterSpacing: 4,
                                            fontWeight: FontWeight.bold)),
                              ),
                            ] else ...[
                              Text(
                                  controller.usingAdb
                                      ? 'Connected through ADB'
                                      : 'Connected to $peer',
                                  style: theme.textTheme.titleMedium),
                              const SizedBox(height: 10),
                              const Text(
                                  'Changes are saved on this phone. Reloading the browser requires a new session.'),
                            ],
                            const SizedBox(height: 18),
                            const Text(
                                'Momentum keeps the screen awake while sharing. Locking the phone or switching apps ends sharing. Paired sessions last up to one hour.'),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              onPressed: controller.stop,
                              icon: const Icon(Icons.stop_circle_outlined),
                              label: const Text('Stop sharing'),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LocalWebInstructions extends StatelessWidget {
  const _LocalWebInstructions();

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            key: const PageStorageKey('local-web-instructions'),
            padding: const EdgeInsets.all(16),
            children: [
              _section(context, 'Same Wi-Fi', const [
                'Connect your phone and laptop to the same trusted private Wi-Fi network.',
              ]),
              _section(context, 'Phone hotspot', const [
                'Turn on your phone’s password-protected hotspot. Join that hotspot from your laptop’s Wi-Fi menu.',
              ]),
              _section(context, 'Pair your laptop', const [
                '1. Open the Connect tab and tap Start Local Web. Allow Nearby devices or Local network access if Android asks.',
                '2. If two addresses appear, choose the one for the network your laptop joined. For a hotspot, match the Gateway or Router address in your laptop’s Wi-Fi details. Interface names such as wlan0 and swlan0 vary by phone.',
                '3. On your laptop, open the full http:// address shown on your phone, including the port. Enter the eight-digit code within five minutes.',
                'Momentum keeps the screen awake while sharing. Tap Stop sharing when you’re done.',
              ]),
              _section(context, 'If the page won’t open', const [
                'Check Android Settings → Apps → Momentum → Permissions. Allow Nearby devices or Local network if listed, then return to Momentum.',
                'Try your phone’s hotspot if the Wi-Fi blocks connections between devices.',
                'The eight-digit code pairs one browser tab for one session. Start Local Web again for a new address and code after sharing ends or you reload the browser.',
              ]),
            ],
          ),
        ),
      );

  Widget _section(
          BuildContext context, String title, List<String> paragraphs) =>
      Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child:
                    Text(title, style: Theme.of(context).textTheme.titleLarge),
              ),
              for (final paragraph in paragraphs)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(paragraph),
                ),
            ],
          ),
        ),
      );
}

/// Remains visible while navigating between the phone's tabs.
class LocalWebBar extends StatelessWidget {
  const LocalWebBar({super.key, required this.controller});
  final LocalWebController controller;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (_, __) {
        if (controller.url == null) return const SizedBox.shrink();
        return Material(
          color: colors.secondaryContainer,
          child: SafeArea(
            top: false,
            bottom: MediaQuery.sizeOf(context).width >= 840,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                Icon(Icons.devices, color: colors.onSecondaryContainer),
                const SizedBox(width: 10),
                Expanded(
                    child: Text(
                        controller.peer == null
                            ? 'Local Web · Pairing'
                            : 'Local Web · Connected',
                        style: TextStyle(color: colors.onSecondaryContainer))),
                TextButton(
                    onPressed: controller.stop, child: const Text('Stop')),
              ]),
            ),
          ),
        );
      },
    );
  }
}
