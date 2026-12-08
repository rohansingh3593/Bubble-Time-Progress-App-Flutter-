import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';

import 'voice_device_harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final app = VoiceDeviceHarness()..register();

  testWidgets('VA_COMMAND_001 typed task command persists the reviewed fields',
      (tester) async {
    await app.mount(tester);
    await app.openVoice(tester);
    await app.applyTyped(tester,
        'Add blue notebook on 2027-04-13 at 6:30 pm for 25 minutes with steps plan, send');
    expect(app.tasks, isEmpty, reason: 'Applying a draft must not save it.');
    await app.save(tester);
    await app.reopenStore();

    expect(app.tasks, hasLength(1));
    final saved = app.tasks.single;
    expect(saved.task, 'blue notebook');
    expect(saved.dueDate, DateTime(2027, 4, 13, 18, 30));
    expect(saved.estimatedMinutes, 25);
    expect(saved.steps!.map((step) => (step.name, step.minutes)),
        [('plan', 13), ('send', 12)]);
  });

  testWidgets('VA_COMMAND_002 edits the selected ID and preserves other data',
      (tester) async {
    final step = TaskStep(name: 'Outline', minutes: 15);
    final source = Task(
      task: 'Original report',
      dueDate: auditDay,
      description: 'Original notes',
      priority: 'High',
      steps: [step],
    );
    final other = Task(task: 'Other report', dueDate: auditDay);
    await app.store.addTask(auditDay, source);
    await app.store.addTask(auditDay, other);
    await app.mount(tester, source: source);
    await app.openVoice(tester, editing: true);
    await app.applyTyped(tester, 'Rename Other report to Unwanted rename');
    expect(find.text('Use an edit or rename command for this task.'),
        findsOneWidget);
    await app.applyTyped(tester, 'Rename this task to Weekly report');
    expect(app.tasks.singleWhere((task) => task.id == source.id).task,
        source.task);
    await app.save(tester, editing: true);
    await app.reopenStore();

    expect(app.tasks, hasLength(2));
    final updated = app.tasks.singleWhere((task) => task.id == source.id);
    expect(updated.task, 'Weekly report');
    expect(updated.description, source.description);
    expect(updated.priority, source.priority);
    expect(updated.steps!.single.id, step.id);
    expect(
        app.tasks.singleWhere((task) => task.id == other.id).task, other.task);
  });

  testWidgets(
      'VA_COMMAND_003 unsupported and incomplete commands write nothing',
      (tester) async {
    await app.mount(tester);
    await app.openVoice(tester);
    await app.applyTyped(tester, '');
    expect(find.text('Speak or type a task first.'), findsOneWidget);
    await app.applyTyped(tester, 'Delete blue notebook');
    expect(
        find.textContaining('Deletion and negative commands'), findsOneWidget);
    await tapVisible(tester, find.text('Cancel voice input'));
    await tester.pumpAndSettle();
    expect(app.tasks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('VA_COMMAND_004 repeated confirmation leaves one saved task',
      (tester) async {
    await app.mount(tester);
    await app.openVoice(tester);
    await app.applyTyped(tester, 'Add blue notebook for ten minutes');
    final save = find.widgetWithText(ElevatedButton, 'Add Task');
    await tapVisible(tester, save);
    // A second tap before the next frame reaches the same visible Save control.
    if (save.evaluate().isNotEmpty) await tester.tap(save);
    await waitFor(tester, () => find.byType(AlertDialog).evaluate().isEmpty,
        'Repeated confirmation left the task form open.');
    await tester.pumpAndSettle();
    await app.reopenStore();
    expect(app.tasks.map((task) => task.task), ['blue notebook']);
  });
}
