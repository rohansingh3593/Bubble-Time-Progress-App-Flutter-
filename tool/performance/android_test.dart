import 'dart:io';
import 'dart:isolate';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/main.dart';
import 'package:momentum/screens/magic_todo/magic_focus_screen.dart';
import 'package:momentum/screens/magic_todo/magic_saved_focus.dart';
import 'package:momentum/screens/task_screen.dart';
import 'package:momentum/services/offline_voice_service.dart';
import 'package:path_provider/path_provider.dart';

import 'task_workload.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  const selectedCount = int.fromEnvironment('MAGIC_PERF_TASK_COUNT');
  for (final count
      in volumes.where((n) => selectedCount == 0 || n == selectedCount)) {
    testWidgets('$count tasks in the Android profile app', (tester) async {
      final directory =
          await (await getTemporaryDirectory()).createTemp('perf_');
      final workload = TaskWorkload(count, directory.path);
      addTearDown(() async {
        await Hive.close();
        await directory.delete(recursive: true);
      });
      await workload.seed();
      await workload.runStorage();
      workload.report();
      workload.samples.clear();
      try {
        await runWidgets(tester, workload);
      } finally {
        workload.report();
      }
    }, timeout: const Timeout(Duration(minutes: 8)));
  }

  testWidgets('focus timer resource windows at 10000 tasks', (tester) async {
    final directory =
        await (await getTemporaryDirectory()).createTemp('focus_perf_');
    final workload = TaskWorkload(volumes.last, directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    await workload.seed();
    try {
      await runFocus(tester, workload);
    } finally {
      workload.report();
    }
  }, skip: selectedCount != 0 && selectedCount != volumes.last);

  testWidgets('native speech decoder from a staged PCM fixture',
      (tester) async {
    final external = await getExternalStorageDirectory();
    final sample = File('${external!.path}/sample.pcm');
    final pcm = await sample.readAsBytes();
    expect(pcm.length, 212000);
    final directory =
        await (await getTemporaryDirectory()).createTemp('speech_');
    addTearDown(() => directory.delete(recursive: true));
    for (final name in [
      'encoder.int8.onnx',
      'decoder.int8.onnx',
      'tokens.txt'
    ]) {
      final bytes = await rootBundle.load('assets/offline_voice/$name');
      await File('${directory.path}/$name').writeAsBytes(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes));
    }
    final input = <String, Object>{
      'path': directory.path,
      'pcm': pcm,
      'language': 'en'
    };
    final samples = <int>[];
    String? expected;
    for (var i = 0; i < 12; i++) {
      final clock = Stopwatch()..start();
      final text = await Isolate.run(() => transcribeOfflinePcm(input));
      samples.add(clock.elapsedMicroseconds);
      expect(text.trim().split(RegExp(r'\s+')).length, greaterThan(3));
      expected ??= text;
      expect(text, expected);
    }
    emit({'count': 0, 'metric': 'speech_decode', 'values': samples});
  },
      skip: !const bool.fromEnvironment('MAGIC_PERF_VOICE'),
      timeout: const Timeout(Duration(minutes: 5)));
}

Future<void> runWidgets(WidgetTester tester, TaskWorkload workload) async {
  const uiTrials =
      int.fromEnvironment('MAGIC_PERF_UI_TRIALS', defaultValue: trials);
  final storage = workload.storage;
  final frames = <FrameTiming>[];
  void onFrames(List<FrameTiming> values) => frames.addAll(values);
  tester.testTextInput.register();
  SchedulerBinding.instance.addTimingsCallback(onFrames);
  try {
    for (var i = -3; i < uiTrials; i++) {
      final include = i >= 0;
      await tester.pumpWidget(const SizedBox.shrink());
      await workload.measure('today_first_frame', () async {
        await tester.pumpWidget(
            MyApp(hiveService: storage, fontFamilyOverride: 'Roboto'));
        expect(find.text('Next up'), findsOneWidget);
      }, include: include);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await workload.measure('task_list_first_frame', () async {
        await tester.pumpWidget(MaterialApp(
            home: TaskScreen(
          date: workload.today,
          hiveService: storage,
        )));
        expect(find.text('Search tasks'), findsOneWidget);
        expect(find.byType(ListView), findsOneWidget);
      }, include: include);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(const SizedBox.shrink());
    await tester
        .pumpWidget(MyApp(hiveService: storage, fontFamilyOverride: 'Roboto'));
    await tester.pumpAndSettle();
    for (var i = -3; i < uiTrials; i++) {
      final name = 'UI trial $i';
      await tester.tap(find.text('Add task'));
      await tester.pumpAndSettle();
      final field = find.widgetWithText(TextField, 'Task Name *');
      await tester.enterText(field, name);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final save = find.widgetWithText(ElevatedButton, 'Add Task');
      await tester.ensureVisible(save);
      await tester.pump();
      await workload.measure('create_task_ui', () async {
        await tester.tap(save);
        await waitFor(tester, () => save.evaluate().isEmpty);
      }, include: i >= 0);
      final saved = storage
          .getTasksForDate(workload.today)
          .singleWhere((task) => task.task == name);
      await tester.pumpAndSettle();
      await tester.pumpWidget(MaterialApp(
          home: TaskScreen(date: workload.today, hiveService: storage)));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.widgetWithText(TextField, 'Search tasks'), name);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Actions for $name'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit details'));
      await tester.pumpAndSettle();
      await tester.enterText(field, '$name revised');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final edit = find.widgetWithText(ElevatedButton, 'Save task');
      await tester.ensureVisible(edit);
      await tester.pump();
      await workload.measure('edit_task_ui', () async {
        await tester.tap(edit);
        await waitFor(tester, () => edit.evaluate().isEmpty);
      }, include: i >= 0);
      expect(storage.findStoredTask(saved.id)?.task, '$name revised');
      await tester.pumpAndSettle();
      await storage.deleteTaskByReference(saved);
      await tester.pumpWidget(
          MyApp(hiveService: storage, fontFamilyOverride: 'Roboto'));
      await tester.pumpAndSettle();
    }

    await Future<void>.delayed(const Duration(seconds: 2));
  } finally {
    tester.testTextInput.unregister();
    SchedulerBinding.instance.removeTimingsCallback(onFrames);
    await tester.pumpWidget(const SizedBox.shrink());
    for (final frame in frames) {
      workload.record('frame_build', frame.buildDuration.inMicroseconds);
      workload.record('frame_raster', frame.rasterDuration.inMicroseconds);
      workload.record('frame_total_span', frame.totalSpan.inMicroseconds);
    }
  }
}

Future<void> runFocus(WidgetTester tester, TaskWorkload workload) async {
  final storage = workload.storage;
  await tester
      .pumpWidget(MyApp(hiveService: storage, fontFamilyOverride: 'Roboto'));
  await tester.pumpAndSettle();
  final source = storage.findStoredTask('perf-0')!;
  final context = tester.element(find.text('Next up'));
  final focus = openSavedMagicFocus(context, storage, source);
  await waitFor(
      tester, () => find.byType(MagicFocusScreen).evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  for (var i = 0; i < 3; i++) {
    for (final running in [false, true]) {
      final label = running ? 'focus_running' : 'focus_paused';
      final start = processTicks();
      final rssStart = ProcessInfo.currentRss;
      final clock = Stopwatch()..start();
      await Future<void>.delayed(const Duration(seconds: 15));
      workload.record('${label}_us', clock.elapsedMicroseconds);
      workload.record('${label}_ticks', processTicks() - start);
      final rss = ProcessInfo.currentRss;
      workload.record('${label}_rss', rss);
      workload.record('${label}_rss_delta', rss - rssStart);
      await tester.tap(find.text(running
          ? 'Pause'
          : i == 0
              ? 'Start timer'
              : 'Resume'));
      await tester.pumpAndSettle();
    }
  }
  expect(storage.magicFocusCheckpoint!.elapsedSeconds, greaterThan(0));
  Navigator.of(tester.element(find.byType(MagicFocusScreen))).pop();
  await tester.pumpAndSettle();
  await focus;
  await tester.pumpWidget(const SizedBox.shrink());
}

Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
  final clock = Stopwatch()..start();
  while (!ready() && clock.elapsed < const Duration(seconds: 5)) {
    await tester.pump(const Duration(milliseconds: 5));
  }
  expect(ready(), isTrue);
}

int processTicks() {
  final stat = File('/proc/self/stat').readAsStringSync();
  final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
  return int.parse(fields[11]) + int.parse(fields[12]);
}
