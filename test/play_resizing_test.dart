import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/portable_backup_view.dart';
import 'package:momentum/services/hive_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('offline task survives cold starts and a leap-day midnight move',
      () async {
    final dir = await Directory.systemTemp.createTemp('play-fresh-');
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    Future<HiveService> start() async {
      await Hive.close();
      Hive.init(dir.path);
      final service = HiveService.forTesting(boxName: 'play_fresh');
      await service.init(storagePath: dir.path);
      return service;
    }

    final lateDay = DateTime(2028, 2, 29, 23, 59);
    final midnight = DateTime(2028, 3);
    var app = await start();
    Iterable<Task> records() => app
        .getAllTasksByDate(includeJournal: false)
        .values
        .expand((tasks) => tasks);
    expect(records(), isEmpty);
    final task = Task(
      id: 'fixture',
      task: 'योजना 🌱',
      dueDate: lateDay,
      steps: [TaskStep(id: 'part', name: 'مراجعة')],
    );
    await app.addTask(lateDay, task);
    app = await start();
    final saved = records().single;
    expect(saved.task, task.task);
    expect(saved.dueDate, lateDay);
    final moved = saved.copyWith(dueDate: midnight, description: '日程');
    expect(await app.updateTaskByReference(saved, moved), isTrue);
    app = await start();
    final updated = records().single;
    expect(updated.id, task.id);
    expect(updated.dueDate, midnight);
    expect(updated.description, moved.description);
    expect(updated.steps!.single.id, 'part');
    expect(updated.steps!.single.name, 'مراجعة');
    expect(await app.deleteTaskByReference(updated), isTrue);
    app = await start();
    expect(records(), isEmpty);
  });

  testWidgets('backup entry survives rotation, tablet and split-screen resize',
      (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    final page = PortableBackupView(
      service: HiveService.forTesting(boxName: 'unused'),
    );
    const locales = [Locale('en', 'IN'), Locale('en', 'US')];
    const sizes = [
      Size(320, 568),
      Size(568, 320),
      Size(1280, 800),
      Size(440, 800),
    ];
    const draft = '01234567 89abcdef';
    final input = find.byType(TextField);
    for (final (index, size) in sizes.indexed) {
      await t.binding.setSurfaceSize(size);
      final locale = locales[index % locales.length];
      await t.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: locales,
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              alwaysUse24HourFormat: index.isEven,
              textScaler: const TextScaler.linear(1.5),
            ),
            child: page,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(Localizations.localeOf(t.element(input)), locale);
      if (index == 0) await t.enterText(input, draft);
      final field = t.widget<TextField>(input);
      expect(field.controller!.text, draft);
      expect(field.obscureText, isTrue);
      final verify = find.text('Verify backup');
      await t.ensureVisible(verify);
      await t.pumpAndSettle();
      expect(verify.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    await t.tap(find.text('Verify backup'));
    await t.pumpAndSettle();
    expect(find.textContaining('all 64 characters'), findsOneWidget);
    expect(t.widget<TextField>(input).controller!.text, isEmpty);
  });
}
