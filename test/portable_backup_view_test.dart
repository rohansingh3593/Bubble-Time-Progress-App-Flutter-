import 'dart:async';

import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/screens/portable_backup_view.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/portable_backup.dart';

final _key = List.filled(8, '0123abcd').join();
final _groups = List.filled(8, '0123abcd').join(' ');

class _Operations extends Fake implements PortableBackup {
  final calls = <String>[];
  BackupResult? result = BackupResult(records: 12, images: 7);
  Object? failure;
  Completer<BackupResult?>? pending;

  @override
  Future<String> newKey() async => _key;

  Future<BackupResult?> _run(String name, String key) async {
    calls.add(name);
    expect(key, _key);
    final error = failure;
    if (error != null) throw error;
    final wait = pending;
    if (wait != null) return wait.future;
    return result;
  }

  @override
  Future<BackupResult?> savePair(String key) => _run('save', key);

  @override
  Future<BackupResult?> verify(String key) => _run('verify', key);

  @override
  Future<BackupResult?> restore(String key) => _run('restore', key);
}

Future<_Operations> _open(WidgetTester tester) async {
  final ops = _Operations();
  await tester.pumpWidget(
    MaterialApp(
      home: PortableBackupView(
        service: HiveService.forTesting(boxName: 'unused'),
        operations: ops,
      ),
    ),
  );
  return ops;
}

Future<void> _tap(WidgetTester tester, String name) async {
  final button = find.text(name);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, [String? key]) async {
  await tester.enterText(find.byType(TextField), key ?? _groups.toUpperCase());
  await tester.pump();
}

void main() {
  testWidgets('save requires recording and matching a hidden key', (t) async {
    final ops = await _open(t);
    await _tap(t, 'Create backup');
    expect(find.text(_groups), findsNothing);
    await _tap(t, 'Show key');
    expect(find.text(_groups), findsOneWidget);
    await _tap(t, 'Hide key');
    expect(find.text(_groups), findsNothing);
    await _enter(t, _key.replaceFirst('0', '1'));
    await _tap(t, 'Save two copies');
    expect(find.textContaining('keys do not match'), findsOneWidget);
    expect(ops.calls, isEmpty);
    await _enter(t);
    await _tap(t, 'Save two copies');
    expect(ops.calls, ['save']);
    expect(find.textContaining('Both copies verified'), findsOneWidget);
    expect(find.text('Show key'), findsNothing);
    expect(find.textContaining(_key), findsNothing);
    await _tap(t, 'Verify backup');
    expect(ops.calls, ['save']);
    expect(find.textContaining('all 64 characters'), findsOneWidget);
  });

  testWidgets('edits during export require a fresh backup', (t) async {
    final ops = await _open(t);
    ops.result = const BackupResult(
      records: 3,
      images: 1,
      changedDuringExport: true,
    );
    await _tap(t, 'Create backup');
    await _enter(t);
    await _tap(t, 'Save two copies');
    expect(find.textContaining('include the latest edits'), findsOneWidget);
    expect(find.text('Create backup'), findsOneWidget);
  });

  testWidgets('inactive app hides the key and cancellation discards it',
      (t) async {
    final ops = await _open(t);
    ops.result = null;
    await _tap(t, 'Create backup');
    await _tap(t, 'Show key');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(find.text(_groups), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _enter(t);
    await _tap(t, 'Save two copies');
    expect(find.textContaining('could not be confirmed'), findsOneWidget);
    await _tap(t, 'Cancel');
    expect(find.text('Show key'), findsNothing);
    expect(find.text('Create backup'), findsOneWidget);
    expect(ops.calls, ['save']);
  });

  testWidgets('verification never imports and must be explicitly repeated',
      (t) async {
    final ops = await _open(t);
    final field = t.widget<TextField>(find.byType(TextField));
    expect(field.obscureText, isTrue);
    expect(field.enableSuggestions, isFalse);
    await _enter(t);
    await _tap(t, 'Verify backup');
    expect(ops.calls, ['verify']);
    expect(find.textContaining('12 records, 7 images.'), findsOneWidget);
    await _tap(t, 'Restore backup');
    expect(find.byType(AlertDialog), findsNothing);
    await _enter(t);
    await _tap(t, 'Restore backup');
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('empty planner'), findsWidgets);
    await _tap(t, 'Cancel');
    expect(ops.calls, ['verify']);
    expect(find.text('Restore cancelled.'), findsOneWidget);
    ops.result = null;
    await _enter(t);
    await _tap(t, 'Verify backup');
    expect(find.text('File selection cancelled.'), findsOneWidget);
  });

  for (final repeated in [false, true]) {
    testWidgets('restore confirmation and reopen guidance, retry $repeated',
        (t) async {
      final ops = await _open(t);
      ops.result = BackupResult(
        records: 2,
        images: 0,
        alreadyRestored: repeated,
      );
      await _enter(t);
      await _tap(t, 'Restore backup');
      expect(ops.calls, isEmpty);
      await _tap(t, 'Choose file to restore');
      expect(ops.calls, ['restore']);
      final label = repeated ? 'Already restored.' : 'Restored.';
      expect(find.textContaining(label), findsOneWidget);
      expect(find.textContaining('Close and reopen'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });
  }

  testWidgets('back cannot reopen stale editors after restore', (t) async {
    final ops = _Operations();
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => PortableBackupView(
                    service: HiveService.forTesting(boxName: 'unused'),
                    operations: ops,
                  ),
                ),
              ),
              child: const Text('Old editor'),
            ),
          ),
        ),
      ),
    );
    await _tap(t, 'Old editor');
    await _enter(t);
    await _tap(t, 'Restore backup');
    await _tap(t, 'Choose file to restore');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Old editor', skipOffstage: false), findsNothing);
    expect(find.byType(PortableBackupView, skipOffstage: false), findsNothing);
    final messenger = t.binding.defaultBinaryMessenger;
    var closed = false;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') closed = true;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await _tap(t, 'Close Momentum');
    expect(closed, isTrue);
  });

  testWidgets('errors stay private and preserve the retry controls', (t) async {
    final ops = await _open(t);
    for (final entry in {
      const FormatException('sensitive'): 'damaged',
      StateError('sensitive'): 'pending edits',
      Exception('sensitive'): 'available storage',
    }.entries) {
      ops.failure = entry.key;
      await _enter(t);
      await _tap(t, 'Verify backup');
      expect(find.textContaining(entry.value), findsOneWidget);
      expect(find.textContaining('sensitive'), findsNothing);
      expect(find.textContaining(_key), findsNothing);
    }
  });

  testWidgets('one operation at a time on a small screen', (t) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.binding.setSurfaceSize(const Size(320, 480));
    final ops = await _open(t);
    final pending = Completer<BackupResult?>();
    ops.pending = pending;
    await _enter(t);
    final verify = find.text('Verify backup');
    await t.ensureVisible(verify);
    await t.pumpAndSettle();
    await t.tap(verify);
    await t.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Restore backup'), findsNothing);
    pending.complete(ops.result);
    await t.pumpAndSettle();
    expect(ops.calls, ['verify']);
    expect(t.takeException(), isNull);
  });
}
