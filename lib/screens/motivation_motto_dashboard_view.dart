import 'package:material_ui/material_ui.dart';
import '../widgets/recoverable_delete.dart';

import '../constants/dashboard_themes.dart';
import '../models/motivation_motto.dart';
import '../utils/text_formatters.dart';
import '../services/hive_service.dart';

class MotivationMottoDashboardView extends StatefulWidget {
  final HiveService hiveService;
  const MotivationMottoDashboardView({super.key, required this.hiveService});

  @override
  State<MotivationMottoDashboardView> createState() =>
      _MotivationMottoDashboardViewState();
}

class _MotivationMottoDashboardViewState
    extends State<MotivationMottoDashboardView> {
  static const categories = [
    'Focus',
    'Discipline',
    'Health',
    'Study',
    'Work',
    'Confidence',
    'No Smoking',
    'Fitness',
    'Spiritual',
    'Custom'
  ];
  static const frequencies = [15, 30, 60, 120];

  DashboardThemeStyle get style =>
      DashboardThemeStyle.of(widget.hiveService.getDashboardTheme(),
          palette: widget.hiveService.getDashboardPalette());

  String _frequencyLabel(int minutes) {
    if (minutes <= 0) return '30 sec';
    if (minutes == 60) return '1 hour';
    if (minutes == 120) return '2 hours';
    return '$minutes min';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Motivation')),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('add-motivation-motto'),
        onPressed: () => _showMottoEditor(),
        icon: const Icon(Icons.add),
        label: const Text('Add quote'),
      ),
      body: ValueListenableBuilder(
        valueListenable: widget.hiveService.getBoxListenable(),
        builder: (context, box, _) {
          final mottos = widget.hiveService.getMotivationMottos();
          final featured = widget.hiveService.getFeaturedMotivationMotto();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              _heroCard(featured),
              const SizedBox(height: 12),
              ExpansionTile(
                  title: const Text('Reminder settings'),
                  children: [_settingsCard()]),
              const SizedBox(height: 16),
              Text('Saved quotes',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              if (mottos.isEmpty) _emptyCard() else ...mottos.map(_mottoCard),
            ],
          );
        },
      ),
    );
  }

  Widget _heroCard(MotivationMotto? motto) => Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: motto == null
              ? Text('No featured quote',
                  style: Theme.of(context).textTheme.titleMedium)
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Today’s quote',
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 8),
                  _premiumQuoteBlock(motto),
                  const SizedBox(height: 8),
                  Text(
                      toTitleCaseMetadata([
                        motto.category,
                        motto.enabled ? 'Active' : 'Disabled'
                      ]),
                      style: TextStyle(
                          color: style.textMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w500)),
                ]),
        ),
      );

  Widget _settingsCard() {
    final settings = widget.hiveService.getMottoReminderSettings();
    final selectedFrequency = frequencies.contains(settings.frequencyMinutes)
        ? settings.frequencyMinutes
        : 15;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SwitchListTile(
            value: settings.popupEnabled,
            contentPadding: EdgeInsets.zero,
            title: const Text('Quote reminders'),
            subtitle: const Text('Show quotes while using the app'),
            onChanged: (value) => widget.hiveService.saveMottoReminderSettings(
                MottoReminderSettings(
                    popupEnabled: value,
                    frequencyMinutes: settings.frequencyMinutes,
                    activeOnly: settings.activeOnly)),
          ),
          DropdownButtonFormField<int>(
            initialValue: selectedFrequency,
            decoration: const InputDecoration(labelText: 'Frequency'),
            items: frequencies
                .map((m) =>
                    DropdownMenuItem(value: m, child: Text(_frequencyLabel(m))))
                .toList(),
            onChanged: (value) {
              if (value != null) {
                widget.hiveService.saveMottoReminderSettings(
                    MottoReminderSettings(
                        popupEnabled: settings.popupEnabled,
                        frequencyMinutes: value,
                        activeOnly: settings.activeOnly));
              }
            },
          ),
          SwitchListTile(
            value: settings.activeOnly,
            contentPadding: EdgeInsets.zero,
            title: const Text('Show only while app is active'),
            subtitle: const Text('Background notifications are unavailable.'),
            onChanged: (value) => widget.hiveService.saveMottoReminderSettings(
                MottoReminderSettings(
                    popupEnabled: settings.popupEnabled,
                    frequencyMinutes: settings.frequencyMinutes,
                    activeOnly: value)),
          ),
        ]),
      ),
    );
  }

  Widget _emptyCard() => Card(
      child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text('No saved quotes',
              style: Theme.of(context).textTheme.bodyMedium)));

  Widget _mottoCard(MotivationMotto motto) => Card(
        margin: const EdgeInsets.only(bottom: 10),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _premiumQuoteBlock(motto),
            const SizedBox(height: 10),
            Text(
                toTitleCaseMetadata(
                    [motto.category, motto.enabled ? 'Active' : 'Disabled']),
                style: TextStyle(
                    color: style.textMuted,
                    fontSize: 12,
                    fontWeight: FontWeight.w500)),
            if (motto.title.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(toTitleCase(motto.title),
                      style: TextStyle(
                          color: style.textMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w500))),
            Wrap(spacing: 8, children: [
              FilterChip(
                  label: const Text('Favorite'),
                  selected: motto.favorite,
                  onSelected: (_) => widget.hiveService.setMotivationMottoFlag(
                      motto.id,
                      favorite: !motto.favorite)),
              FilterChip(
                  label: const Text('Pinned'),
                  selected: motto.pinned,
                  onSelected: (_) => widget.hiveService
                      .setMotivationMottoFlag(motto.id, pinned: !motto.pinned)),
              FilterChip(
                  label: const Text('Today’s Motto'),
                  selected: motto.todaysMotto,
                  onSelected: (_) => widget.hiveService.setMotivationMottoFlag(
                      motto.id,
                      todaysMotto: !motto.todaysMotto)),
            ]),
            Padding(
              padding: const EdgeInsets.all(8),
              child: OverflowBar(
                alignment: MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () => _showMottoEditor(motto: motto),
                    child: const Text('Edit'),
                  ),
                  TextButton(
                    onPressed: () => widget.hiveService.setMotivationMottoFlag(
                      motto.id,
                      enabled: !motto.enabled,
                    ),
                    child: Text(motto.enabled ? 'Disable' : 'Enable'),
                  ),
                  TextButton(
                    onPressed: () => recoverableDelete(
                      context,
                      label: 'quote',
                      remove: () =>
                          widget.hiveService.deleteMotivationMotto(motto.id),
                      restore: () =>
                          widget.hiveService.saveMotivationMotto(motto),
                    ),
                    child: const Text('Delete'),
                  ),
                ],
              ),
            ),
          ]),
        ),
      );

  Widget _premiumQuoteBlock(MotivationMotto motto,
          {double quoteFontSize = 18}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(motto.quote,
              style: TextStyle(
                  color: style.textPrimary,
                  fontSize: quoteFontSize,
                  fontWeight: FontWeight.w500,
                  height: 1.35)),
          if (motto.author.trim().isNotEmpty)
            Text(toTitleCase(motto.author.trim()),
                style: Theme.of(context).textTheme.bodySmall),
        ],
      );

  Future<void> _showMottoEditor({MotivationMotto? motto}) async {
    bool saving = false;
    String? error;
    final title =
        TextEditingController(text: motto?.title ?? motto?.description ?? '');
    final quote = TextEditingController(text: motto?.quote ?? '');
    final author = TextEditingController(text: motto?.author ?? '');
    final mood = TextEditingController(text: motto?.mood ?? '');
    var category =
        categories.contains(motto?.category) ? motto!.category : 'Focus';
    var enabled = motto?.enabled ?? true;
    await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => StatefulBuilder(
            builder: (context, setDialogState) => AlertDialog(
                  title: Text(motto == null
                      ? 'Add Motivation Motto'
                      : 'Edit Motivation Motto'),
                  content: SingleChildScrollView(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    TextField(
                        controller: title,
                        decoration: const InputDecoration(
                            labelText: 'Title (Optional)')),
                    TextField(
                        controller: quote,
                        maxLines: 3,
                        decoration: InputDecoration(
                            labelText: 'Quote / Motto *', errorText: error)),
                    TextField(
                        controller: author,
                        decoration: const InputDecoration(
                            labelText: 'Author / Source (Optional)')),
                    DropdownButtonFormField<String>(
                        initialValue: category,
                        decoration:
                            const InputDecoration(labelText: 'Category'),
                        items: categories
                            .map((c) =>
                                DropdownMenuItem(value: c, child: Text(c)))
                            .toList(),
                        onChanged: (v) =>
                            setDialogState(() => category = v ?? category)),
                    TextField(
                        controller: mood,
                        decoration: const InputDecoration(labelText: 'Mood')),
                    SwitchListTile(
                        value: enabled,
                        title: const Text('Enable'),
                        onChanged: (v) => setDialogState(() => enabled = v)),
                  ])),
                  actions: [
                    TextButton(
                        onPressed: saving ? null : () => Navigator.pop(context),
                        child: const Text('Cancel')),
                    ElevatedButton(
                        onPressed: saving
                            ? null
                            : () async {
                                if (quote.text.trim().isEmpty) {
                                  setDialogState(() => error = 'Enter a quote');
                                  return;
                                }
                                setDialogState(() {
                                  saving = true;
                                  error = null;
                                });
                                final titleText = title.text.trim();
                                final saved = (motto ??
                                        MotivationMotto.create(
                                            quote: quote.text.trim()))
                                    .copyWith(
                                        quote: quote.text.trim(),
                                        title: titleText,
                                        description: titleText,
                                        category: toTitleCase(category),
                                        mood: toTitleCase(mood.text.trim()),
                                        author: author.text.trim(),
                                        enabled: enabled);
                                try {
                                  await widget.hiveService
                                      .saveMotivationMotto(saved);
                                  if (context.mounted) Navigator.pop(context);
                                } catch (_) {
                                  if (context.mounted) {
                                    setDialogState(() {
                                      saving = false;
                                      error = 'Could not save. Please retry.';
                                    });
                                  }
                                }
                              },
                        child: const Text('Save'))
                  ],
                )));
    await Future<void>.delayed(const Duration(milliseconds: 350));
    title.dispose();
    quote.dispose();
    author.dispose();
    mood.dispose();
  }
}
