import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/reward_money.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/screens/home_views.dart';
import 'package:momentum/services/api_client.dart';
import 'package:momentum/services/cloud_snapshot_staging.dart';
import 'package:momentum/services/cloud_sync_credentials.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/services/recovery_import_service.dart';
import 'package:momentum/services/sync_service.dart';

import 'support/hive_widget_interaction.dart';

final _day = DateTime(2026, 12, 10, 9);
const _token = 'local-fixture-token';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late Directory directory;
  late _ControlledCloud cloud;
  late HiveService first;
  late HiveService second;

  Future<void> initialize({
    String firstBox = 'client_a',
    String secondBox = 'client_b',
  }) async {
    directory = await Directory.systemTemp.createTemp('momentum_sync_');
    Hive.init(directory.path);
    cloud = await _ControlledCloud.start();
    first = cloud.client(firstBox);
    second = cloud.client(secondBox);
    await first.init();
    await second.init();
  }

  Future<void> cleanUp() async {
    await first.disconnectCloudSync();
    await second.disconnectCloudSync();
    await cloud.close();
    await Hive.close();
    await directory.delete(recursive: true);
  }

  Future<Task> makeConflict({List<TaskStep>? steps}) async {
    final task = Task(
        id: 'phase-06-conflict',
        task: 'Original title',
        description: 'Original notes',
        dueDate: _day,
        steps: steps);
    cloud.seed(task);
    await first.connectCloudSync(_token);
    await second.connectCloudSync(_token);
    await first.disconnectCloudSync();
    final local = _saved(first).single;
    await first.saveTaskChanges(
        local, local.copyWith(task: 'Local title', description: 'Local notes'));
    final remote = _saved(second).single;
    await second.saveTaskChanges(remote,
        remote.copyWith(task: 'Cloud title', description: 'Cloud notes'));
    await second.pullCloudTasks();
    await first.connectCloudSync(_token);
    return task;
  }

  Task pagedTask(String id) => Task(id: id, task: 'Task $id', dueDate: _day);

  test('DATA-01 rejected oversized edits stay queued until corrected',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = pagedTask('size-limited');
    cloud.seed(task);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync(forgetStoredCredential: false);
    final original = _saved(first).single;
    final pendingKey = '__cloud_pending__${task.id}';
    const unsent = 'Notes preserved when the service rejects the task size.';
    await first.saveTaskChanges(
        original, original.copyWith(description: unsent));

    cloud.oversizedWrites.add(task.id);
    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(first.cloudSyncError, contains('Shorten a rejected task'));
    expect(_saved(first).single.description, unsent);
    expect((Hive.box<List>('client_a').get(pendingKey)![1] as Task).description,
        unsent);
    expect(cloud.successfulWrites, isEmpty);
    expect(cloud.rows[task.id]!['description'], original.description);

    final rejected = _saved(first).single;
    await first.saveTaskChanges(
        rejected, rejected.copyWith(description: 'Shortened notes'));
    cloud.oversizedWrites.clear();
    await first.connectCloudSync(_token);
    expect(cloud.rows[task.id]!['description'], 'Shortened notes');
    expect(Hive.box<List>('client_a').containsKey(pendingKey), isFalse);
    expect(cloud.successfulWrites, [task.id]);
  });

  test('F04 empty, single and multiple pages reconcile the same account',
      () async {
    await initialize();
    addTearDown(cleanUp);
    cloud.pagedSnapshots = true;
    await first.connectCloudSync(_token);
    expect(_saved(first), isEmpty);
    cloud.seed(pagedTask('one'));
    await first.pullCloudTasks();
    expect(_saved(first).map((task) => task.id), ['one']);
    cloud.seed(pagedTask('two'));
    cloud.seed(pagedTask('three'));
    await first.pullCloudTasks();
    expect(_saved(first).map((task) => task.id),
        unorderedEquals(['one', 'two', 'three']));
    expect(Hive.isBoxOpen('client_a_cloud_snapshot_v2'), isFalse);
  });

  for (final fault in [
    'network',
    'duplicate',
    'missing',
    'wrong-owner',
    'bad-record',
    'task-too-large'
  ]) {
    test('F04 $fault final page cannot overwrite or delete local data',
        () async {
      await initialize();
      addTearDown(cleanUp);
      cloud.pagedSnapshots = true;
      cloud.seed(pagedTask('deleted-remotely'));
      cloud.seed(pagedTask('edited'));
      await first.connectCloudSync(_token);
      cloud.rows.remove('deleted-remotely');
      cloud.rows['edited']!['title'] = 'Remote edit';
      cloud.seed(pagedTask('incoming'));
      cloud.seed(pagedTask('last'));
      cloud.pageFault = fault;
      await first.pullCloudTasks();
      expect(first.cloudSyncState.value, CloudSyncState.failed);
      if (fault == 'task-too-large') {
        expect(first.cloudSyncError, contains('oid-000000000000000000000001'));
      }
      expect(_saved(first).map((task) => task.task),
          unorderedEquals(['Task deleted-remotely', 'Task edited']));
      expect(Hive.isBoxOpen('client_a_cloud_snapshot_v2'), isFalse);
      cloud.pageFault = null;
      await first.connectCloudSync(_token);
      expect(_saved(first).map((task) => task.task),
          unorderedEquals(['Remote edit', 'Task incoming', 'Task last']));
    });
  }

  test('F04 pages restart after a revision change and retain offline edits',
      () async {
    await initialize();
    addTearDown(cleanUp);
    cloud.pagedSnapshots = true;
    for (final id in ['a', 'b', 'c']) {
      cloud.seed(pagedTask(id));
    }
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    final local = _saved(first).firstWhere((task) => task.id == 'b');
    await first.saveTaskChanges(
        local, local.copyWith(description: 'Offline edit'));
    cloud.pageFault = 'invalidate-once';
    final requests = cloud.pagedRequests;
    await first.connectCloudSync(_token);
    expect(cloud.pagedRequests - requests, greaterThanOrEqualTo(4));
    expect(cloud.rows['b']!['description'], 'Offline edit');
    expect(
        _saved(first).map((task) => task.id), unorderedEquals(['a', 'b', 'c']));
  });

  test('F04 local changes made between pages merge against the completed pull',
      () async {
    await initialize();
    addTearDown(cleanUp);
    cloud.pagedSnapshots = true;
    for (final id in ['a', 'b', 'c']) {
      cloud.seed(pagedTask(id));
    }
    await first.connectCloudSync(_token);
    cloud.rows['c']!['title'] = 'Remote title';
    final arrived = cloud.continuationArrived = Completer<void>();
    final release = cloud.releaseContinuation = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final pull = first.pullCloudTasks();
    await arrived.future.timeout(const Duration(seconds: 8));
    final local = _saved(first).firstWhere((task) => task.id == 'c');
    await first.saveTaskChanges(
        local, local.copyWith(description: 'Local notes'));
    release.complete();
    await pull;
    final merged = _saved(first).firstWhere((task) => task.id == 'c');
    expect(merged.task, 'Remote title');
    expect(merged.description, 'Local notes');
    expect(cloud.rows['c']!['description'], 'Local notes');
  });

  test('F04 startup discards interrupted staging without changing active tasks',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.addTask(_day, pagedTask('local'));
    final staging =
        await Hive.openLazyBox<dynamic>('client_a_cloud_snapshot_v2');
    await staging.put(0, '{"user_id":"alice","task_id":"partial"}');
    await staging.close();
    await Hive.box<List>('client_a').close();
    first = cloud.client('client_a');
    await first.init();
    expect(_saved(first).map((task) => task.id), ['local']);
    expect(await Hive.boxExists('client_a_cloud_snapshot_v2'), isFalse);
  });

  test('F04 a staged page changed on disk cannot become authoritative',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final box = await Hive.openLazyBox<dynamic>('staged_integrity');
    final stage = CloudSnapshotStaging(box);
    await stage.download(
        'alice',
        (_) async => {
              'user_id': 'alice',
              'snapshot_id': 'fixture-snapshot',
              'revision': 1,
              'page': 0,
              'offset': 0,
              'total': 0,
              'complete': true,
              'next_cursor': null,
              'tasks': [],
            });
    await box.put(0, '[{"user_id":"alice","task_id":"different"}]');
    await expectLater(stage.records.toList(), throwsFormatException);
  });

  test('FT04 confirms a field merge and converges across clients after restart',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = await makeConflict();
    final cloudRecord = cloud.rows[task.id]!['_id'];
    await first.disconnectCloudSync();
    await Hive.box<List>('client_a').close();
    first = cloud.client('client_a');
    await first.init();
    expect(first.cloudTaskConflicts.single.remote!.task, 'Cloud title');
    expect(first.cloudTaskConflicts.single.local.task, 'Local title');
    await first.connectCloudSync(_token);

    final review = first.cloudTaskConflicts.single;
    expect(review.fields.map((field) => field.label), ['Title', 'Notes']);
    expect(review.fields.every((field) => field.overlaps), isTrue);
    await first.resolveCloudConflict(review, CloudConflictDecision.merge,
        localFields: {'Notes'});
    await second.pullCloudTasks();
    expect(first.cloudTaskConflicts, isEmpty);
    expect(_saved(first).single.task, 'Cloud title');
    expect(_saved(first).single.description, 'Local notes');
    expect(_saved(second).single.id, task.id);
    expect(_saved(second).single.description, 'Local notes');
    expect(cloud.rows[task.id]!['_id'], cloudRecord);
    expect(cloud.rows, hasLength(1));
  });

  test('FT04 rejects a replacement that arrives during a guarded resolution',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = await makeConflict();
    final review = first.cloudTaskConflicts.single;
    final arrived = cloud.nextWriteArrived = Completer<void>();
    final release = cloud.releaseNextWrite = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final applying =
        first.resolveCloudConflict(review, CloudConflictDecision.keepLocal);
    final rejected = expectLater(applying, throwsA(isA<CloudSyncException>()));
    await arrived.future.timeout(const Duration(seconds: 8));
    cloud.rows[task.id] = {
      ...cloud.rows[task.id]!,
      '_id': cloud.nextRecordId(),
      'title': 'Replacement cloud task',
    };
    release.complete();
    await rejected;
    expect(cloud.rows[task.id]!['title'], 'Replacement cloud task');
    final latest = first.cloudTaskConflicts.single;
    expect(latest.remote!.task, 'Replacement cloud task');
    await expectLater(
        first.resolveCloudConflict(review, CloudConflictDecision.keepLocal),
        throwsA(isA<CloudSyncException>()));
    await first.resolveCloudConflict(latest, CloudConflictDecision.keepRemote);
    expect(_saved(first).single.task, 'Replacement cloud task');
    expect(first.cloudTaskConflicts, isEmpty);
  });

  test('FT04 failed resolutions keep local intent through restart', () async {
    await initialize();
    addTearDown(cleanUp);
    final task = await makeConflict();
    cloud.unavailableWrites.add(task.id);
    await expectLater(
        first.resolveCloudConflict(
            first.cloudTaskConflicts.single, CloudConflictDecision.keepLocal),
        throwsA(isA<CloudSyncException>()));
    expect(cloud.rows[task.id]!['title'], 'Cloud title');
    await first.disconnectCloudSync();
    await Hive.box<List>('client_a').close();
    first = cloud.client('client_a');
    await first.init();
    expect(first.cloudTaskConflicts.single.local.task, 'Local title');
    cloud.unavailableWrites.clear();
    await first.connectCloudSync(_token);
    expect(cloud.rows[task.id]!['title'], 'Cloud title');

    cloud.invalidWriteAcknowledgement = true;
    await expectLater(
        first.resolveCloudConflict(
            first.cloudTaskConflicts.single, CloudConflictDecision.keepLocal),
        throwsA(isA<CloudSyncException>()));
    expect(cloud.rows[task.id]!['title'], 'Local title');
    expect(first.cloudTaskConflicts, hasLength(1));
    final writes = cloud.successfulWrites.length;
    cloud.invalidWriteAcknowledgement = false;
    await first.connectCloudSync(_token);
    await first.resolveCloudConflict(
        first.cloudTaskConflicts.single, CloudConflictDecision.keepLocal);
    expect(cloud.successfulWrites.length, writes);
    expect(cloud.rows[task.id]!['title'], 'Local title');
    expect(first.cloudTaskConflicts, isEmpty);
  });

  test('FT04 cannot resurrect a verified deletion and can accept it locally',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = await makeConflict();
    await second.deleteTaskByReference(_saved(second).single);
    await second.pullCloudTasks();
    await first.pullCloudTasks();
    final review = first.cloudTaskConflicts.single;
    expect(review.remote, isNull);
    expect(review.canKeepLocal, isFalse);
    await expectLater(
        first.resolveCloudConflict(review, CloudConflictDecision.keepLocal),
        throwsA(isA<CloudSyncException>()));
    await first.resolveCloudConflict(review, CloudConflictDecision.keepRemote);
    expect(cloud.rows[task.id], isNull);
    expect(_saved(first), isEmpty);
    expect(first.cloudTaskConflicts, isEmpty);
  });

  test('FT04 replays an accepted cross-date resolution after interruption',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = await makeConflict();
    final serverBefore = cloud.rows[task.id]!;
    final key = '__cloud_pending__${task.id}';
    final box = Hive.box<List>('client_a');
    final target = DateTime(2026, 12, 11, 9);
    final accepted = task.copyWith(task: 'Merged title', dueDate: target);
    const revision = '2026-12-11T12:00:00Z';
    cloud.rows[task.id] = {
      ...ApiClient.taskToPayload(accepted),
      '_id': serverBefore['_id'],
      'updated_at': revision,
    };
    // Simulate process termination after persisting the server acknowledgement
    // and before applying it to any local task buckets.
    await first.disconnectCloudSync();
    await box.put(key, [
      ...box.get(key)!,
      null,
      null,
      [
        accepted,
        revision,
        serverBefore['_id'],
        [cloud.api, 'fixture-owner']
      ],
    ]);
    await box.close();
    first = cloud.client('client_a');
    await first.init();
    expect(first.cloudTaskConflicts, hasLength(1));
    final writes = cloud.successfulWrites.length;
    cloud.sessionOwner = 'different-owner';
    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(first.cloudTaskConflicts, hasLength(1));
    expect(_saved(first).single.task, 'Local title');
    cloud.sessionOwner = 'fixture-owner';
    await first.connectCloudSync(_token);
    expect(cloud.successfulWrites.length, writes);
    expect(first.cloudTaskConflicts, isEmpty);
    expect(_saved(first).single.id, task.id);
    expect(_saved(first).single.dueDate, target);
    expect(_saved(first).single.task, 'Merged title');
    expect(Hive.box<List>('client_a').containsKey(key), isFalse);
  });

  test('FT04 a confirmed queued deletion affects only the reviewed revision',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(id: 'review-delete', task: 'Original', dueDate: _day);
    cloud.seed(task);
    await first.connectCloudSync(_token);
    await second.connectCloudSync(_token);
    await first.disconnectCloudSync();
    await first.deleteTaskByReference(_saved(first).single);
    final latest = _saved(second).single;
    await second.saveTaskChanges(latest, latest.copyWith(task: 'Newer'));
    await second.pullCloudTasks();
    await first.connectCloudSync(_token);

    final review = first.cloudTaskConflicts.single;
    expect(review.localDeleted, isTrue);
    expect(review.remote!.task, 'Newer');
    expect(cloud.deleteRequests, 0);
    await first.resolveCloudConflict(review, CloudConflictDecision.keepLocal);
    await second.pullCloudTasks();
    expect(cloud.deleteRequests, 1);
    expect(cloud.rows, isEmpty);
    expect(_saved(first), isEmpty);
    expect(_saved(second), isEmpty);
    expect(first.cloudTaskConflicts, isEmpty);
  });

  testWidgets('FT04 Settings opens conflict review and cancel preserves data',
      (tester) async {
    await tester.runAsync(initialize);
    addTearDown(cleanUp);
    await tester.runAsync(makeConflict);
    await tester.pumpWidget(MaterialApp(home: SettingsView(service: first)));
    final entry = find.text('Review sync conflicts');
    await tester.scrollUntilVisible(entry, 350);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local title'));
    await tester.pumpAndSettle();
    expect(find.text('Review sync conflict'), findsOneWidget);
    expect(find.text('Cloud title'), findsOneWidget);
    expect(find.text('Changed on both sides'), findsWidgets);
    await tester.tap(find.text('Keep Remote'));
    await tester.pumpAndSettle();
    expect(find.text('Confirm resolution'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(_saved(first).single.task, 'Local title');
    expect(first.cloudTaskConflicts, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('conflict review refreshes a stale merge and persists the retry',
      (tester) async {
    const firstBox = 'stale_merge_a';
    const secondBox = 'stale_merge_b';
    await tester.runAsync(
      () => initialize(firstBox: firstBox, secondBox: secondBox),
    );
    Completer<void>? heldWrite;

    try {
      final task = (await tester.runAsync(() => makeConflict(steps: [
            TaskStep(id: 'review', name: 'Review notes'),
            TaskStep(id: 'check', parentId: 'review', name: 'Check sources'),
          ])))!;
      final originalCloudRow = Map<String, dynamic>.of(cloud.rows[task.id]!);
      final previousWrites = List<String>.of(cloud.successfulWrites);
      final pendingKey = '__cloud_pending__${task.id}';
      await tester.runAsync(first.disconnectCloudSync);

      await tester.pumpWidget(MaterialApp(home: SettingsView(service: first)));
      final reviewEntry = find.text('Review sync conflicts');
      await tester.scrollUntilVisible(reviewEntry, 350);
      await tapVisible(tester, reviewEntry);
      await tapVisible(tester, find.text('Local title'));

      Finder button(String label) => find.widgetWithText(FilledButton, label);

      Future<void> openMergeConfirmation() async {
        final review = button('Review merge');
        await Scrollable.ensureVisible(tester.element(review), alignment: 0.5);
        await tester.pump();
        await tester.runAsync(() => tester.tap(review.hitTestable()));
        await tester.pumpAndSettle();
        expect(find.text('Confirm resolution'), findsOneWidget);
      }

      final merge = button('Merge fields');
      expect(
          find.text('Reconnect cloud sync in Settings to apply a resolution.'),
          findsOneWidget);
      expect(tester.widget<FilledButton>(merge).onPressed, isNull);
      expect(cloud.rows[task.id], originalCloudRow);
      expect(Hive.box<List>(firstBox).containsKey(pendingKey), isTrue);

      await tester.runAsync(() => first.connectCloudSync(_token));
      await tester.pumpAndSettle();
      await tapVisible(tester, merge);
      final localNotes =
          find.widgetWithText(CheckboxListTile, 'Use local notes');
      expect(tester.widget<CheckboxListTile>(localNotes).value, isFalse);
      await tapVisible(tester, localNotes);
      expect(tester.widget<CheckboxListTile>(localNotes).value, isTrue);
      await openMergeConfirmation();

      final arrived = cloud.nextWriteArrived = Completer<void>();
      final release = cloud.releaseNextWrite = Completer<void>();
      heldWrite = release;
      final apply = button('Apply resolution');
      await tester.runAsync(() => tester.tap(apply.hitTestable()));
      await waitForHive(tester, () => arrived.isCompleted,
          expected: 'Confirming sends a revision-guarded merge request');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(tester.widget<FilledButton>(button('Review merge')).onPressed,
          isNull);

      final newestCloudRow = {
        ...originalCloudRow,
        'title': 'Newest cloud title',
        'updated_at': '2026-12-11T00:01:00.000Z',
      };
      cloud.rows[task.id] = newestCloudRow;
      await tester.runAsync(() async => release.complete());
      final rejected = find.text(
          'The server could not apply this resolution. Review the latest version and try again.');
      await waitForHive(tester, () => tester.any(rejected),
          expected: 'A superseded revision refreshes the conflict review');
      await tester.pumpAndSettle();
      expect(find.text('Newest cloud title'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(cloud.rows[task.id], newestCloudRow);
      expect(cloud.successfulWrites, previousWrites);
      expect(_saved(first).single.description, 'Local notes');

      await tapVisible(tester, merge);
      expect(tester.widget<CheckboxListTile>(localNotes).value, isFalse);
      await tapVisible(tester, localNotes);
      await openMergeConfirmation();
      final retryArrived = cloud.nextWriteArrived = Completer<void>();
      final releaseRetry = cloud.releaseNextWrite = Completer<void>();
      heldWrite = releaseRetry;
      String retryOutcome() {
        final received = retryArrived.isCompleted;
        final writes = cloud.successfulWrites.length - previousWrites.length;
        final pending = Hive.box<List>(firstBox).containsKey(pendingKey);
        final remaining = first.cloudTaskConflicts.length;
        final busy = tester.any(find.byType(LinearProgressIndicator));
        return 'Server received retry=$received, writes=$writes, '
            'pending=$pending, conflicts=$remaining, busy=$busy';
      }

      await tester.runAsync(() => tester.tap(apply.hitTestable()));
      await waitForHive(
        tester,
        () => retryArrived.isCompleted,
        expected: 'The reviewed retry sends a revision-guarded merge request',
        describeFailure: retryOutcome,
      );
      await tester.runAsync(() async => releaseRetry.complete());
      await waitForHive(
        tester,
        () =>
            tester.any(find.text('No task conflicts to review.')) &&
            first.cloudTaskConflicts.isEmpty,
        expected: 'The reviewed merge clears the pending conflict',
        describeFailure: retryOutcome,
      );
      await tester.pumpAndSettle();
      expect(Hive.box<List>(firstBox).containsKey(pendingKey), isFalse);
      expect(cloud.successfulWrites, [...previousWrites, task.id]);
      expect(cloud.rows.keys, [task.id]);
      expect(cloud.rows[task.id]!['_id'], newestCloudRow['_id']);
      expect(cloud.rows[task.id]!['updated_at'],
          isNot(newestCloudRow['updated_at']));

      final merged =
          task.copyWith(task: 'Newest cloud title', description: 'Local notes');
      final expectedPayload = ApiClient.taskToPayload(merged);
      expect(ApiClient.taskToPayload(_saved(first).single), expectedPayload);
      expect(
          ApiClient.taskToPayload(
              ApiClient.taskFromPayload(cloud.rows[task.id]!)),
          expectedPayload);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      late Future<void> reopen;
      var reopened = false;
      await tester.runAsync(() async {
        reopen = (() async {
          try {
            await second.pullCloudTasks();
            await first.disconnectCloudSync();
            await Hive.box<List>(firstBox).close();
            first = cloud.client(firstBox);
            await first.init();
          } finally {
            reopened = true;
          }
        })();
        reopen.ignore();
      });
      await waitForHive(tester, () => reopened,
          expected: 'The second client syncs and the first can reopen Hive');
      await tester.runAsync(() => reopen);
      expect(first.cloudTaskConflicts, isEmpty);
      expect(ApiClient.taskToPayload(_saved(first).single), expectedPayload);
      expect(ApiClient.taskToPayload(_saved(second).single), expectedPayload);
      expect(tester.takeException(), isNull);
    } finally {
      if (heldWrite case final write? when !write.isCompleted) {
        await tester.runAsync(() async => write.complete());
      }
      await tester.pumpWidget(const SizedBox());
      late Future<void> cleanup;
      var cleaned = false;
      await tester.runAsync(() async {
        cleanup = cleanUp().whenComplete(() => cleaned = true);
        cleanup.ignore();
      });
      await waitForHive(tester, () => cleaned,
          expected: 'The isolated sync fixture closes');
      await tester.runAsync(() => cleanup);
    }
  });

  test('native sync stops at a WebSocket redirect before authentication',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <String>[];
    server.listen((request) async {
      requests.add(request.uri.path);
      if (request.uri.path == '/ws') {
        request.response
          ..statusCode = HttpStatus.temporaryRedirect
          ..headers.set(HttpHeaders.locationHeader, '/other');
      }
      await request.response.close();
    });
    final service = SyncService(
        websocketUrl: 'ws://127.0.0.1:${server.port}/ws',
        apiClient: ApiClient(accessToken: _token));
    addTearDown(service.dispose);

    await expectLater(service.connect(), throwsException);
    expect(requests, ['/ws']);
    expect(service.isConnected, isFalse);
  });

  test('sync-disabled builds retain pending creates, edits and deletes',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final edited = Task(id: 'edited', task: 'Before', dueDate: _day);
    final deleted = Task(id: 'deleted', task: 'Remove', dueDate: _day);
    for (final task in [edited, deleted]) {
      cloud.seed(task);
    }
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    await Hive.box<List>('client_a').close();

    first = cloud.client('client_a', enabled: false);
    await first.init();
    final reads = cloud.getRequests;
    final move = _day.add(const Duration(days: 1));
    await first.saveTaskChanges(
        edited,
        edited.copyWith(
            description: 'Edited with sync disabled', dueDate: move));
    expect(await first.deleteTaskByReference(deleted), isTrue);
    final created = Task(id: 'created', task: 'Added offline', dueDate: _day);
    await first.addTask(_day, created);
    expect(cloud.getRequests, reads);
    expect(cloud.rows[deleted.id], isNotNull);
    expect(cloud.successfulWrites, isEmpty);
    await Hive.box<List>('client_a').close();

    first = cloud.client('client_a');
    await first.init();
    await first.connectCloudSync(_token);
    expect(_saved(first).map((task) => task.id),
        unorderedEquals([edited.id, created.id]));
    expect(cloud.rows[edited.id]!['description'], 'Edited with sync disabled');
    expect(ApiClient.taskFromPayload(cloud.rows[edited.id]!).dueDate, move);
    expect(cloud.rows[created.id]!['title'], 'Added offline');
    expect(cloud.rows[deleted.id], isNull);
    expect(cloud.deleteRequests, 1);
    await first.pullCloudTasks();
    expect(cloud.successfulWrites, unorderedEquals([edited.id, created.id]));
    expect(cloud.deleteRequests, 1);
  });

  test(
      'securely stored session reauthenticates after restart and forgets token',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final credentials = _TestCredentialStore();
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.connectCloudSync(_token);
    final saved = credentials.credential!;
    expect(saved.owner, 'fixture-owner');
    expect(saved.apiBaseUrl, cloud.api);
    final metadata = Hive.box<List>('client_a').get('__meta_cloud_account__');
    expect(metadata, [cloud.api, 'fixture-owner']);
    expect(metadata!.contains(_token), isFalse);
    final sessionChecks = cloud.sessionRequests;

    await first.disconnectCloudSync(forgetStoredCredential: false);
    await Hive.box<List>('client_a').close();
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.cloudSessionRestoration;
    expect(cloud.sessionRequests, sessionChecks + 1);
    expect(first.cloudSyncState.value, CloudSyncState.connected);

    await first.disconnectCloudSync();
    expect(credentials.credential, isNull);
    await Hive.box<List>('client_a').close();
    await first.init();
    await first.cloudSessionRestoration;
    expect(first.cloudSyncState.value, CloudSyncState.disconnected);
    expect(cloud.sessionRequests, sessionChecks + 1);
  });

  test('failed secure write leaves no saved session to restore', () async {
    await initialize();
    addTearDown(cleanUp);
    final credentials = _TestCredentialStore()..rejectWrites = true;
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.connectCloudSync(_token);
    expect(credentials.credential, isNull);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    expect(first.cloudSyncCredentialState.value,
        CloudSyncCredentialState.saveFailed);
    await first.addTask(
        _day, Task(id: 'during-session', task: 'Keep', dueDate: _day));
    await _until(() => cloud.rows.containsKey('during-session'));
    final sessionChecks = cloud.sessionRequests;

    await first.disconnectCloudSync(forgetStoredCredential: false);
    await Hive.box<List>('client_a').close();
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.cloudSessionRestoration;
    expect(first.cloudSyncState.value, CloudSyncState.disconnected);
    expect(cloud.sessionRequests, sessionChecks);
    expect(_saved(first).single.id, 'during-session');
    expect(
        Hive.box<List>('client_a').values.toString(), isNot(contains(_token)));
  });

  test('F03 failed secure deletion blocks restart until explicit reconnect',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final credentials = _TestCredentialStore();
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.connectCloudSync(_token);
    final journal = JournalEntry(
      date: _day,
      mood: 'Good',
      reflection: 'Keep the original journal',
      completedTasks: 1,
      totalTasks: 2,
      productivityScore: 50,
    );
    await first.saveJournalEntry(journal);
    await first.setStartScreen(2);
    final source =
        await File('${directory.path}/fixture-image').writeAsBytes([8, 3, 9]);
    final attachment = await first.persistPickedImage(source.path);
    final reward = RewardGoal(
        id: 'disconnect-reward',
        name: 'Keep the original reward',
        targetAmountRupees: 25,
        createdAt: _day,
        imagePath: attachment);
    await first.saveRewardGoal(reward);
    expect(first.getAllJournalEntries(), hasLength(1));
    expect(first.getRewardGoals(), hasLength(1));
    expect(first.getStartScreen(), 2);
    expect(await File(attachment).readAsBytes(), [8, 3, 9]);

    credentials.rejectClears = true;
    await first.disconnectCloudSync();
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(credentials.credential, isNotNull);
    await first.addTask(
        _day, Task(id: 'disconnect-pending', task: 'Keep', dueDate: _day));
    final sessionRequests = cloud.sessionRequests;
    final box = Hive.box<List>('client_a');
    final pendingKeys = box.keys
        .whereType<String>()
        .where((key) => key.startsWith('__cloud_pending__'))
        .toList();
    expect(pendingKeys, hasLength(1));
    await box.close();
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.cloudSessionRestoration;
    expect(cloud.sessionRequests, sessionRequests);
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(first.cloudDisconnectRetryNeeded, isTrue);
    expect(_saved(first).single.id, 'disconnect-pending');
    expect(first.getAllJournalEntries().single.toStorageList(),
        journal.toStorageList());
    final savedReward = first.getRewardGoals().single;
    expect(savedReward.id, reward.id);
    expect(savedReward.name, reward.name);
    expect(savedReward.targetAmountRupees, reward.targetAmountRupees);
    expect(savedReward.savedAmountRupees, reward.savedAmountRupees);
    expect(savedReward.galleryImages, hasLength(1));
    expect(await File(savedReward.coverImagePath).readAsBytes(), [8, 3, 9]);
    expect(first.getStartScreen(), 2);
    expect(await File(attachment).readAsBytes(), [8, 3, 9]);
    expect(cloud.successfulWrites, isEmpty);
    expect(Hive.box<List>('client_a').containsKey(pendingKeys.single), isTrue);

    credentials.rejectClears = false;
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    expect(cloud.rows.containsKey('disconnect-pending'), isTrue);
    await first.disconnectCloudSync(forgetStoredCredential: false);
    await Hive.box<List>('client_a').close();
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.cloudSessionRestoration;
    expect(first.cloudSyncState.value, CloudSyncState.connected);
  });

  test('F03 failed disconnect persistence stops sync and can be retried',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final credentials = _TestCredentialStore()..rejectClears = true;
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.connectCloudSync(_token);
    await Hive.box<List>('client_a').close();

    await first.disconnectCloudSync();
    expect(first.cloudDisconnectRetryNeeded, isTrue);
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(first.cloudSyncError, contains('Could not save your disconnect'));
    expect(credentials.credential, isNotNull);
    final sessionRequests = cloud.sessionRequests;

    await first.init();
    await first.cloudSessionRestoration;
    expect(cloud.sessionRequests, sessionRequests);
    credentials.rejectClears = false;
    await first.disconnectCloudSync();
    expect(first.cloudDisconnectRetryNeeded, isFalse);
    expect(first.cloudSyncState.value, CloudSyncState.disconnected);
    expect(credentials.credential, isNull);
  });

  test('VALIDATION-01 reviewed recovery keeps sync disconnected after restart',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final credentials = _TestCredentialStore();
    addTearDown(() => credentials.rejectClears = false);
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.connectCloudSync(_token);
    final savedCredential = credentials.credential;
    expect(savedCredential, isNotNull);

    // Reviewed recovery archives older settings instead of applying them.
    final backup = jsonEncode({
      'schema': 1,
      'source': 'com.example.momentum',
      'sections': {
        for (final section in RecoveryImportService.sections) section: [],
        'settings': [
          {
            'id': 'connected-settings',
            'reviewed': true,
            'evidence': ['synthetic connected-session capture'],
            'cloudSyncEnabled': true,
          },
        ],
        'journals': [
          {
            'id': 'old-journal',
            'reviewed': true,
            'evidence': ['synthetic journal capture'],
            'date': '2026-12-09',
            'mood': 'Good',
            'reflection': 'Reviewed backup journal',
            'completedTasks': 1,
            'totalTasks': 1,
            'productivityScore': 100,
          },
        ],
      },
    });

    credentials.rejectClears = true;
    await first.disconnectCloudSync();
    expect(first.cloudDisconnectRetryNeeded, isTrue);
    expect(identical(credentials.credential, savedCredential), isTrue);
    final requests = cloud.sessionRequests;
    final box = Hive.box<List>('client_a');
    final importer = RecoveryImportService(box);
    await importer.importReviewed(backup);
    expect(importer.archivedSections()['settings'], hasLength(1));
    await box.close();

    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.cloudSessionRestoration;
    expect(cloud.sessionRequests, requests);
    expect(first.cloudDisconnectRetryNeeded, isTrue);
    expect(identical(credentials.credential, savedCredential), isTrue);
    expect(first.getAllJournalEntries().single.reflection,
        'Reviewed backup journal');
  });

  test('malformed secure credential data cannot leak into exceptions',
      () async {
    const channel = MethodChannel('momentum/cloud_sync_credentials');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(
        channel, (_) async => '{"token":"$_token');
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    await expectLater(
        platformCloudSyncCredentialStore()!.read(),
        throwsA(isA<FormatException>()
            .having((error) => error.source, 'source', isNull)
            .having((error) => error.toString(), 'message',
                isNot(contains(_token)))));
  });

  test(
      'revoked and expired saved credentials are removed without dropping edits',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final credentials = _TestCredentialStore();
    first = cloud.client('client_a', credentialStore: credentials);
    await first.init();
    await first.connectCloudSync(_token);
    final saved = credentials.credential!;
    await first.disconnectCloudSync(forgetStoredCredential: false);
    await first.addTask(_day, Task(id: 'queued', task: 'Keep', dueDate: _day));

    cloud.tokenRevoked = true;
    await first.init();
    await first.cloudSessionRestoration;
    expect(credentials.credential, isNull);
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(_saved(first).single.id, 'queued');
    expect(cloud.successfulWrites, isEmpty);

    await first.disconnectCloudSync(forgetStoredCredential: false);
    credentials.credential = CloudSyncCredential(
      apiBaseUrl: saved.apiBaseUrl,
      webSocketUrl: saved.webSocketUrl,
      owner: saved.owner,
      token: saved.token,
      expiresAt: DateTime.utc(2000),
    );
    final sessionChecks = cloud.sessionRequests;
    cloud.tokenRevoked = false;
    await first.init();
    await first.cloudSessionRestoration;
    expect(credentials.credential, isNull);
    expect(first.cloudSyncState.value, CloudSyncState.disconnected);
    expect(cloud.sessionRequests, sessionChecks);
    expect(_saved(first).single.id, 'queued');
    expect(cloud.successfulWrites, isEmpty);
  });

  test('an account switch cannot read or upload with a linked database',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final remote =
        Task(id: 'original-owner', task: 'Linked task', dueDate: _day);
    cloud.rows[remote.id] = ApiClient.taskToPayload(remote);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    final local = _saved(first).single;
    await first.saveTaskChanges(
        local, local.copyWith(description: 'Offline edit'));
    await Hive.box<List>('client_a').close();
    await first.init();
    final readsBeforeSwitch = cloud.getRequests;

    cloud.sessionOwner = 'different-owner';
    await expectLater(
      first.connectCloudSync(_token),
      throwsA(isA<CloudSyncException>().having(
        (error) => error.message,
        'message',
        contains('another sync account'),
      )),
    );
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(cloud.getRequests, readsBeforeSwitch);
    expect(cloud.successfulWrites, isEmpty);
    expect(_saved(first).single.description, 'Offline edit');
    expect(cloud.sockets, isEmpty);

    cloud.sessionOwner = 'fixture-owner';
    await first.connectCloudSync(_token);
    expect(cloud.rows[remote.id]!['description'], 'Offline edit');
    expect(cloud.successfulWrites, [remote.id]);
  });

  test('expired credentials and rate limiting preserve pending edits',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    final offline = Task(id: 'pending', task: 'Created offline', dueDate: _day);
    await first.addTask(_day, offline);
    final readsBeforeFailures = cloud.getRequests;

    await expectLater(
      first.connectCloudSync('expired-fixture-token'),
      throwsA(isA<CloudSyncException>().having(
        (error) => error.message,
        'message',
        contains('rejected the token'),
      )),
    );
    expect(cloud.getRequests, readsBeforeFailures);
    cloud.snapshotStatus = 429;
    await expectLater(
      first.connectCloudSync(_token),
      throwsA(isA<CloudSyncException>().having(
        (error) => error.message,
        'message',
        contains('limiting sync requests'),
      )),
    );
    expect(cloud.getRequests, readsBeforeFailures + 1);
    expect(_saved(first).single.id, offline.id);
    expect(cloud.successfulWrites, isEmpty);

    cloud.snapshotStatus = 200;
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    expect(cloud.rows[offline.id]!['title'], offline.task);
    expect(cloud.successfulWrites, [offline.id]);
  });

  test('a newer local edit survives acknowledgement of an in-flight update',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(id: 'concurrent', task: 'Before', dueDate: _day);
    cloud.rows[task.id] = ApiClient.taskToPayload(task);
    await first.connectCloudSync(_token);
    final original = _saved(first).single;
    final requestArrived = cloud.nextWriteArrived = Completer<void>();
    final release = cloud.releaseNextWrite = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    await first.saveTaskChanges(
        original, original.copyWith(task: 'First edit'));
    final pull = first.pullCloudTasks();
    await requestArrived.future.timeout(const Duration(seconds: 5));
    final newer = _saved(first).single;
    await first.saveTaskChanges(
      newer,
      newer.copyWith(description: 'Second edit during upload'),
    );
    release.complete();
    await pull;
    await first.pullCloudTasks();
    await second.connectCloudSync(_token);

    expect(cloud.successfulWrites, [task.id, task.id]);
    expect(_saved(second).single.task, 'First edit');
    expect(_saved(second).single.description, 'Second edit during upload');
    await first.disconnectCloudSync();
    await Hive.box<List>('client_a').close();
    await first.init();
    await first.connectCloudSync(_token);
    expect(cloud.successfulWrites, [task.id, task.id]);
  });

  test('deleting a task during its first upload uses the acknowledged revision',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    final task =
        Task(id: 'delete-during-upload', task: 'Remove', dueDate: _day);
    final requestArrived = cloud.nextWriteArrived = Completer<void>();
    final release = cloud.releaseNextWrite = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });

    await first.addTask(_day, task);
    final pull = first.pullCloudTasks();
    await requestArrived.future.timeout(const Duration(seconds: 5));
    expect(await first.deleteTaskByReference(task), isTrue);
    release.complete();
    await pull;
    await first.pullCloudTasks();

    expect(_saved(first), isEmpty);
    expect(cloud.rows, isEmpty);
    expect(cloud.successfulWrites, [task.id]);
    expect(cloud.deleteRequests, 1);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    await first.disconnectCloudSync();
    await Hive.box<List>('client_a').close();
    await first.init();
    await first.connectCloudSync(_token);
    expect(_saved(first), isEmpty);
    expect(cloud.deleteRequests, 1);
  });

  for (final legacyAcknowledgement in [false, true]) {
    test(
        'in-flight deletion preserves a newer cloud revision '
        '(legacy response: $legacyAcknowledgement)', () async {
      await initialize();
      addTearDown(cleanUp);
      await first.connectCloudSync(_token);
      final task = Task(id: 'delete-conflict', task: 'Local', dueDate: _day);
      final requestArrived = cloud.nextWriteArrived = Completer<void>();
      final release = cloud.releaseNextWrite = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });

      cloud.legacyCreateAcknowledgement = legacyAcknowledgement;
      cloud.editAfterNextWrite = {'title': 'Newer cloud edit'};
      await first.addTask(_day, task);
      final pull = first.pullCloudTasks();
      await requestArrived.future.timeout(const Duration(seconds: 5));
      expect(await first.deleteTaskByReference(task), isTrue);
      release.complete();
      await pull;
      await first.pullCloudTasks();

      expect(cloud.rows[task.id]!['title'], 'Newer cloud edit');
      expect(_saved(first).single.task, 'Newer cloud edit');
      expect(cloud.deleteRequests, 0);
      expect(first.cloudSyncState.value, CloudSyncState.connectedWithIssues);
    });
  }

  for (final deleteFromReview in [true, false]) {
    test(
        'an offline delete preserves a newer remote edit across restart '
        '(delete from review: $deleteFromReview)', () async {
      await initialize();
      addTearDown(cleanUp);
      const estimate = TaskEstimate(
        low: 10,
        likely: 15,
        high: 20,
        assumptions: 'Original checklist',
        uncertainty: 'Review time',
      );
      final task = Task(
        id: 'delete-conflict',
        task: 'Original',
        dueDate: _day,
        magicEstimate: estimate,
      );
      await first.addTask(_day, task);
      cloud.seed(task);
      await first.connectCloudSync(_token);
      await second.connectCloudSync(_token);
      await first.disconnectCloudSync();
      expect(await first.deleteTaskByReference(_saved(first).single), isTrue);
      await Hive.box<List>('client_a').close();

      final remote = _saved(second).single;
      await second.updateTaskByReference(
          remote, remote.copyWith(task: 'Newer'));
      await second.pullCloudTasks();
      expect(cloud.rows[task.id]?['title'], 'Newer');

      first = cloud.client('client_a');
      await first.init();
      await first.connectCloudSync(_token);
      expect(cloud.rows[task.id]?['title'], 'Newer');
      expect(first.cloudSyncState.value, CloudSyncState.connectedWithIssues);
      final box = Hive.box<List>('client_a');
      expect(box.containsKey('__cloud_pending__${task.id}'), isTrue);
      expect(_saved(first).single.task, 'Newer');
      expect(_saved(first).single.magicEstimate?.toMap(), estimate.toMap());
      await first.pullCloudTasks();
      expect(cloud.rows[task.id]?['title'], 'Newer');
      expect(cloud.deleteRequests, 0);
      if (deleteFromReview) {
        expect(await first.deleteTaskByReference(_saved(first).single), isTrue);
      } else {
        expect(
            await second.deleteTaskByReference(_saved(second).single), isTrue);
        await second.pullCloudTasks();
      }
      await first.pullCloudTasks();
      expect(cloud.rows[task.id], isNull);
      expect(_saved(first), isEmpty);
      expect(box.containsKey('__cloud_pending__${task.id}'), isFalse);
      expect(cloud.deleteRequests, 1);
    });
  }

  test('a missing remote task confirms a queued deletion without re-upload',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(id: 'delete-offline', task: 'Remove me', dueDate: _day);
    cloud.rows[task.id] = ApiClient.taskToPayload(task);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    expect(await first.deleteTaskByReference(_saved(first).single), isTrue);
    cloud.rows.remove(task.id);
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    expect(_saved(first), isEmpty);
    expect(cloud.deleteRequests, 0);
    await first.pullCloudTasks();
    expect(cloud.deleteRequests, 0);
    expect(cloud.rows, isEmpty);
    expect(cloud.successfulWrites, isEmpty);
  });

  test('I03 optional sync replays a nested Magic Todo checklist once',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    await second.connectCloudSync(_token);
    const estimate = TaskEstimate(
      low: 6,
      likely: 9,
      high: 12,
      assumptions: 'Existing notes',
      uncertainty: 'Review time',
    );
    final root = TaskStep(id: 'root', name: 'Prepare release');
    final child = TaskStep(
      id: 'child',
      parentId: root.id,
      name: 'Check the notes',
      minutes: 9,
    );
    final task = Task(
      id: 'magic-checklist',
      task: 'Release checklist',
      dueDate: _day,
      steps: [root, child],
      magicEstimate: estimate,
    );
    await first.addTask(_day, task);
    await _until(() => _saved(second).length == 1);
    expect(_saved(second).single.steps!.map((step) => step.toMap()),
        task.steps!.map((step) => step.toMap()));
    expect(_saved(second).single.magicEstimate, isNull,
        reason: 'Estimate metadata is stored on the originating device.');

    await first.disconnectCloudSync();
    final local = _saved(first).single;
    final updated = child.copyWith(
      status: 'Completed',
      actualMinutes: 7,
      completedAt: _day,
    );
    await first.saveTaskChanges(local, local.copyWith(steps: [root, updated]));
    await Hive.box<List>('client_a').close();
    await first.init();
    expect(_saved(first).single.magicEstimate?.toMap(), estimate.toMap());
    expect(_saved(second).single.steps!.last.isCompleted, isFalse);
    await first.connectCloudSync(_token);
    await second.pullCloudTasks();
    expect(_saved(second).single.id, task.id);
    expect(_saved(second).single.steps!.map((step) => step.toMap()),
        [root.toMap(), updated.toMap()]);
    expect(cloud.successfulWrites, [task.id, task.id]);
    expect(_saved(first).single.magicEstimate?.toMap(), estimate.toMap());
  });

  test(
      'invalid write acknowledgement retains local edits and reconciles before replay',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    cloud.invalidWriteAcknowledgement = true;
    final task =
        Task(id: 'uncertain-create', task: 'Local draft', dueDate: _day);
    await first.addTask(_day, task);
    await first.pullCloudTasks();
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(first.cloudSyncError, contains('invalid sync data'));
    expect(_saved(first).single.id, task.id);
    expect(cloud.successfulWrites, [task.id]);
    expect(
        Hive.box<List>('client_a').containsKey('__cloud_pending__${task.id}'),
        isTrue);

    cloud.invalidWriteAcknowledgement = false;
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    expect(cloud.successfulWrites, [task.id]);
    expect(
        Hive.box<List>('client_a').containsKey('__cloud_pending__${task.id}'),
        isFalse);
  });

  test('AUTH-01 a committed create with rejected credentials reconciles once',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    cloud.rejectCommittedCreateOnce = true;
    final task =
        Task(id: 'committed-create', task: 'Local draft', dueDate: _day);
    final pendingKey = '__cloud_pending__${task.id}';
    await first.addTask(_day, task);
    await _until(() => first.cloudSyncState.value == CloudSyncState.failed);
    final recordId = cloud.rows[task.id]!['_id'];
    expect(recordId, isA<String>());
    expect(cloud.successfulWrites, [task.id]);
    expect(_saved(first).single.id, task.id);
    expect(_saved(first).single.task, task.task);
    expect(Hive.box<List>('client_a').containsKey(pendingKey), isTrue);

    cloud.tokenRevoked = false;
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    expect(cloud.rows.keys, [task.id]);
    expect(cloud.rows[task.id]!['_id'], recordId);
    expect(cloud.successfulWrites, [task.id]);
    expect(_saved(first).single.id, task.id);
    expect(_saved(first).single.task, task.task);
    expect(Hive.box<List>('client_a').containsKey(pendingKey), isFalse);
  });

  test('invalid optional cloud configuration leaves local storage available',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final invalid = HiveService.forTesting(
        boxName: 'invalid_cloud',
        apiBaseUrl: '/relative',
        webSocketUrl: 'ws://127.0.0.1');
    await invalid.init();
    await expectLater(
      invalid.connectCloudSync(_token),
      throwsA(isA<CloudSyncException>().having((error) => error.message,
          'message', contains('endpoints are invalid'))),
    );
    await invalid.addTask(
        _day, Task(task: 'Saved without sync', dueDate: _day));
    expect(_saved(invalid), hasLength(1));
  });

  test('restart replays a local date move to the linked cloud account',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final original = Task(id: 'restart-move', task: 'Move me', dueDate: _day);
    cloud.rows[original.id] = ApiClient.taskToPayload(original);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    final old = _saved(first).single;
    final next = _day.add(const Duration(days: 1));
    final oldKey = _day.toIso8601String().split('T').first;
    final newKey = next.toIso8601String().split('T').first;
    final box = Hive.box<List>('client_a');
    await box.put('__pending_task_move__', [
      oldKey,
      newKey,
      old.copyWith(dueDate: next),
      [oldKey],
      old
    ]);
    await box.close();

    await first.init();
    await first.connectCloudSync(_token);
    expect(_saved(first).single.dueDate, next);
    expect(ApiClient.taskFromPayload(cloud.rows[old.id]!).dueDate, next);
    expect(cloud.successfulWrites, [old.id]);
  });

  test('reads expose one task throughout a journaled cross-date move',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final source = DateTime(2026, 12, 31, 9);
    final target = DateTime(2027, 1, 1, 9);
    final task = Task(id: 'visible-move', task: 'Move me', dueDate: source);
    final moved = task.copyWith(dueDate: target);
    await first.addTask(source, task);
    final box = Hive.box<List>('client_a');
    // Exercise the legacy intent shape that startup still accepts.
    await box.put('__pending_task_move__', ['2026-12-31', '2027-01-01', moved]);

    expect(_saved(first).single.dueDate, source);
    expect(
        first.getTasksForDate(source).any((row) => row.id == task.id), isTrue);
    expect(first.findStoredTask(task.id)!.dueDate, source);

    await box.put('2027-01-01', [moved]);
    expect(box.get('2026-12-31')!.cast<Task>().single.id, task.id);
    expect(_saved(first).single.dueDate, target);
    expect(
        first.getTasksForDate(source).any((row) => row.id == task.id), isFalse);
    expect(
        first.getTasksForDate(target).any((row) => row.id == task.id), isTrue);
    expect(first.findStoredTask(task.id)!.dueDate, target);

    await box.close();
    await first.init();
    expect(_saved(first).single.dueDate, target);
    expect(Hive.box<List>('client_a').get('2026-12-31'), isEmpty);
  });

  for (final sameField in [false, true]) {
    test('offline edit preserves a remote edit, same field = $sameField',
        () async {
      await initialize();
      addTearDown(cleanUp);
      final task = Task(
          id: 'parallel-edits',
          task: 'Original title',
          description: 'Original notes',
          dueDate: _day);
      cloud.rows[task.id] = ApiClient.taskToPayload(task);
      await first.connectCloudSync(_token);
      await second.connectCloudSync(_token);
      await first.disconnectCloudSync();

      final off = _saved(first).single;
      await first.saveTaskChanges(
          off,
          sameField
              ? off.copyWith(task: 'Offline title')
              : off.copyWith(description: 'Offline notes'));
      final online = _saved(second).single;
      await second.saveTaskChanges(
          online, online.copyWith(task: 'Remote title'));
      await second.pullCloudTasks();

      await first.connectCloudSync(_token);
      expect(cloud.rows[task.id]!['title'], 'Remote title');
      expect(cloud.rows[task.id]!['description'],
          sameField ? 'Original notes' : 'Offline notes');
      expect(first.cloudSyncIssueCount, sameField ? 1 : 0);
      expect(_saved(first).single.task,
          sameField ? 'Offline title' : 'Remote title');
    });
  }

  test('two clients replay date moves and partial completion notifications',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    await second.connectCloudSync(_token);
    final step = TaskStep(id: 'step', name: 'Keep details', minutes: 7);
    final task = Task(
      id: 'shared-entity',
      task: 'Original task',
      description: 'Notes',
      category: 'Work',
      dueDate: _day,
      steps: [step],
    );
    await first.addTask(_day, task);
    await _until(() => _saved(second).length == 1);

    final next = _day.add(const Duration(days: 1));
    final last = _day.add(const Duration(days: 2));
    var source = _saved(first).single;
    for (final date in [next, last]) {
      await first.saveTaskChanges(source, source.copyWith(dueDate: date));
      await _until(() => _saved(second).any((item) => item.dueDate == date));
      cloud.notify('schedule_changed', {'task_id': task.id});
      await second.pullCloudTasks();
      expect(_saved(second).single.dueDate, date);
      source = _saved(first).single;
    }

    final caller = ApiClient(baseUrl: cloud.api, accessToken: _token);
    addTearDown(caller.close);
    await caller.completeTask(task.id);
    cloud.notify('task_completed', {'task_id': task.id, 'done': true});
    await _until(() => _saved(second).single.done);
    await second.disconnectCloudSync();
    await Hive.box<List>('client_b').close();
    await second.init();
    final result = _saved(second).single;
    expect(result.id, task.id);
    expect(result.task, task.task);
    expect(result.dueDate, last);
    expect(result.category, 'Work');
    expect(result.description, 'Notes');
    expect(result.done, isTrue);
    expect(result.steps!.single.toMap(), step.toMap());
    expect(second.getTasksForDate(_day).any((item) => item.id == task.id),
        isFalse);
    expect(second.getTasksForDate(next).any((item) => item.id == task.id),
        isFalse);
  });

  test('quarantined slug collisions sync as distinct tasks without overwriting',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final box = Hive.box<List>('client_a');
    await box.put('__meta_schema_version__', [2]);
    final titles = ['Read A+B', 'Read A-B', 'Read A-B', 'Élan', '你好', 'éLAN '];
    final tasks = titles.indexed.map((entry) {
      return Task(
        id: 'local-${entry.$1}',
        task: entry.$2,
        dueDate: _day,
        description: 'Notes ${entry.$1}',
      );
    }).toList();
    final valid = Task(
        id: 'valid',
        task: 'Named',
        dueDate: _day,
        legacyCloudId: 'valid-old-key');
    await box.put('2026-12-10', [...tasks, valid]);
    final sharedKey = ApiClient.legacyTaskCloudId(tasks.first);
    cloud.rows[sharedKey] = {
      ...ApiClient.taskToPayload(tasks.first),
      'task_id': sharedKey,
      'description': 'Ambiguous remote history',
    };
    await first.init();
    final identities = {
      for (final task in _saved(first)) task.id: ApiClient.taskCloudId(task),
    };
    expect(identities.values.toSet(), hasLength(7));
    expect(identities['valid'], 'valid-old-key');
    expect(identities.values, isNot(contains(sharedKey)));
    expect(first.legacyCloudConflictCount, greaterThanOrEqualTo(2));
    await box.put('__meta_schema_version__', [2]);
    await first.init();
    expect({
      for (final task in _saved(first)) task.id: ApiClient.taskCloudId(task),
    }, identities);

    await first.connectCloudSync(_token);
    for (final task in _saved(first)) {
      await first.saveTaskChanges(task, task.copyWith(important: true));
    }
    await first.pullCloudTasks();
    expect(cloud.rows, hasLength(8));
    expect(cloud.rows[sharedKey]!['description'], 'Ambiguous remote history');
    for (final task in tasks) {
      final remote = cloud.rows[identities[task.id]]!;
      expect(remote['entity_id'], task.id);
      expect(remote['description'], task.description);
    }
    await second.connectCloudSync(_token);
    expect(
        _saved(second).map((task) => task.id).toSet(), identities.keys.toSet());
    expect(second.legacyCloudConflictCount, 1);
    expect(cloud.rows[sharedKey]!['description'], 'Ambiguous remote history');
  });

  test(
      'a failed initial pull keeps data and retries without duplicate sessions',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.addTask(_day, Task(task: 'Local only', dueDate: _day));
    cloud.unavailable = true;
    final states = <CloudSyncState>[];
    first.cloudSyncState
        .addListener(() => states.add(first.cloudSyncState.value));
    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(cloud.getRequests, 3);
    expect(states, [
      CloudSyncState.connecting,
      CloudSyncState.synchronizing,
      CloudSyncState.failed
    ]);
    expect(Hive.box<List>('client_a').containsKey('__meta_cloud_account__'),
        isFalse);
    expect(_saved(first).single.task, 'Local only');
    cloud.unavailable = false;
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    await _until(() => cloud.sockets.length == 1);
    expect(cloud.maxSockets, 1);
  });

  test(
      'failed outgoing edits are kept through restart and replayed before pull',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(id: 'offline', task: 'Original', dueDate: _day);
    cloud.rows[task.id] = ApiClient.taskToPayload(task);
    await first.connectCloudSync(_token);
    cloud.unavailable = true;
    await first.saveTaskChanges(
        _saved(first).single, task.copyWith(description: 'Offline edit'));
    await first.pullCloudTasks();
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(_saved(first).single.description, 'Offline edit');
    await Hive.box<List>('client_a').close();
    await first.init();
    cloud.unavailable = false;
    await first.connectCloudSync(_token);
    expect(_saved(first).single.description, 'Offline edit');
    expect(cloud.rows[task.id]!['description'], 'Offline edit');
  });

  test('a dropped socket reconciles missed events and queued edits once',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final local = Task(id: 'pending-reconnect', task: 'Local', dueDate: _day);
    final remote = Task(id: 'missed-change', task: 'Remote', dueDate: _day);
    await first.connectCloudSync(_token);
    final initialSessions = cloud.sessionRequests;
    await cloud.sockets.single.close(WebSocketStatus.goingAway);
    cloud.seed(remote);
    await first.addTask(_day, local);
    expect(_saved(first).single.id, local.id);

    await _until(() =>
        first.cloudSyncState.value == CloudSyncState.connected &&
        cloud.successfulWrites.contains(local.id) &&
        _saved(first).any((task) => task.id == remote.id));
    expect(cloud.sessionRequests, initialSessions + 1);
    expect(cloud.successfulWrites, [local.id]);
    expect(cloud.sockets, hasLength(1));
    expect(cloud.maxSockets, 1);
  });

  test('socket notifications coalesce while a task snapshot is in flight',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    final initialRequests = cloud.getRequests;
    final arrived = cloud.nextSnapshotArrived = Completer<void>();
    final release = cloud.releaseNextSnapshot = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });

    final firstPull = first.pullCloudTasks();
    await arrived.future.timeout(const Duration(seconds: 5));
    final remote =
        Task(id: 'slow-snapshot', task: 'Remote edit', dueDate: _day);
    cloud.seed(remote);
    for (var event = 0; event < 2; event++) {
      cloud.notify('task_updated', {'task_id': remote.id});
      // Let both notifications reach the queue while the first GET is held.
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    release.complete();
    await firstPull;
    await _until(() => _saved(first).any((task) => task.id == remote.id));

    // An explicit pull also acts as a barrier for previously queued work.
    await first.pullCloudTasks();
    expect(cloud.getRequests - initialRequests, 3);
    expect(_saved(first).single.id, remote.id);
    expect(_saved(first).single.task, remote.task);
  });

  test('socket recovery stops when the authenticated owner changes', () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    final initialReads = cloud.getRequests;
    cloud.sessionOwner = 'different-owner';
    await cloud.sockets.single.close(WebSocketStatus.goingAway);
    final local = Task(id: 'private-pending', task: 'Local', dueDate: _day);
    await first.addTask(_day, local);

    await _until(() => first.cloudSyncState.value == CloudSyncState.failed);
    expect(first.cloudSyncError, contains('different sync account'));
    expect(cloud.getRequests, initialReads);
    expect(cloud.successfulWrites, isEmpty);
    expect(_saved(first).single.id, local.id);
    expect(cloud.sockets, isEmpty);
  });

  test('repeated rate limits with Retry-After stop after three safe reads',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    final local = Task(id: 'rate-limited', task: 'Local', dueDate: _day);
    await first.addTask(_day, local);
    final initialReads = cloud.getRequests;
    cloud.snapshotStatus = 429;
    cloud.retryAfter = '0';

    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(cloud.getRequests, initialReads + 3);
    expect(cloud.successfulWrites, isEmpty);
    expect(_saved(first).single.id, local.id);

    cloud.snapshotStatus = 200;
    await first.connectCloudSync(_token);
    expect(cloud.successfulWrites, [local.id]);
  });

  test('a longer server Retry-After defers immediate manual reconnects',
      () async {
    await initialize();
    addTearDown(cleanUp);
    cloud.snapshotStatus = 429;
    cloud.retryAfter = HttpDate.format(
      DateTime.now().toUtc().add(const Duration(minutes: 1)),
    );

    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(cloud.getRequests, 1);
    await expectLater(
      first.connectCloudSync(_token),
      throwsA(isA<CloudSyncException>().having(
          (error) => error.message, 'message', contains('asked you to wait'))),
    );
    expect(cloud.sessionRequests, 1);
    expect(cloud.getRequests, 1);
  });

  test('malformed snapshot JSON leaves pending writes for a known-good retry',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    final local = Task(id: 'bad-json', task: 'Local', dueDate: _day);
    await first.addTask(_day, local);
    final initialReads = cloud.getRequests;
    cloud.malformedSnapshot = true;

    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(first.cloudSyncError, contains('invalid sync data'));
    expect(cloud.getRequests, initialReads + 1);
    expect(cloud.successfulWrites, isEmpty);
    expect(_saved(first).single.id, local.id);

    cloud.malformedSnapshot = false;
    await first.connectCloudSync(_token);
    expect(cloud.successfulWrites, [local.id]);
  });

  test('a slow HTTP response reaches the single-request deadline', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      // Withhold both headers and body until the caller aborts the request.
    });
    final api = ApiClient(
        baseUrl: 'http://127.0.0.1:${server.port}', accessToken: _token);
    addTearDown(api.close);

    await expectLater(api.fetchSyncSession(), throwsA(isA<TimeoutException>()));
  });

  test('a silent socket triggers a disconnect when a heartbeat expires',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final socket = SyncService(
      websocketUrl: 'ws://127.0.0.1:${cloud.server.port}/ws',
      apiClient: ApiClient(baseUrl: cloud.api, accessToken: _token),
      heartbeatInterval: const Duration(milliseconds: 20),
      heartbeatTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(socket.dispose);
    cloud.respondToHeartbeat = false;
    final disconnected = Completer<void>();
    await socket.connect(onDisconnected: disconnected.complete);
    await disconnected.future.timeout(const Duration(seconds: 2));
    expect(socket.isConnected, isFalse);
    await socket.disconnectSocket();
    await _until(() => cloud.sockets.isEmpty);
  });

  test('incomplete snapshots cannot create placeholders or change local data',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(id: 'existing', task: 'Keep local', dueDate: _day);
    await first.addTask(_day, task);
    cloud.rows[task.id] = {'task_id': task.id, 'done': true};
    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(_saved(first).single.task, 'Keep local');
    expect(_saved(first).single.done, isFalse);
  });

  test('legacy partial snapshots defer an offline create across restart',
      () async {
    await initialize();
    addTearDown(cleanUp);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    final local =
        Task(id: 'queued-create', task: 'Offline task', dueDate: _day);
    await first.addTask(_day, local);
    await Hive.box<List>('client_a').close();
    await first.init();

    cloud.legacySnapshot = true;
    await first.connectCloudSync(_token);
    expect(_saved(first).single.id, local.id);
    expect(cloud.rows, isEmpty);
    expect(cloud.successfulWrites, isEmpty);
    expect(first.cloudSyncState.value, CloudSyncState.connectedWithIssues);

    cloud.legacySnapshot = false;
    await first.pullCloudTasks();
    await first.pullCloudTasks();
    expect(cloud.rows[local.id]!['title'], local.task);
    expect(cloud.successfulWrites, [local.id]);
  });

  test('previous backend lacking guarded deletes retains the queued deletion',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(id: 'guarded-delete', task: 'Keep remote', dueDate: _day);
    cloud.seed(task);
    final original = Map<String, dynamic>.of(cloud.rows[task.id]!);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    expect(await first.deleteTaskByReference(task), isTrue);
    await Hive.box<List>('client_a').close();
    await first.init();

    cloud.guardedDeletesSupported = false;
    await first.connectCloudSync(_token);
    expect(cloud.rows[task.id], original);
    expect(cloud.deleteRequests, 1);
    expect(first.cloudSyncState.value, CloudSyncState.connectedWithIssues);

    cloud.guardedDeletesSupported = true;
    await first.pullCloudTasks();
    await first.pullCloudTasks();
    expect(cloud.rows, isEmpty);
    expect(_saved(first), isEmpty);
    expect(cloud.deleteRequests, 2);
  });

  test(
      'R02 keeps absent metadata and applies explicit empty, null and false values',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(
      id: 'local-mapped',
      legacyCloudId: 'legacy-key',
      task: 'Mapped task',
      description: 'My notes',
      category: 'Work',
      priority: 'High',
      delegatedTo: 'Test delegate',
      estimatedMinutes: 35,
      repeatTask: true,
      repeatFrequency: 'Weekly',
      dueDate: _day,
      steps: [TaskStep(id: 'kept-step', name: 'Keep', minutes: 7)],
    );
    await first.addTask(_day, task);
    cloud.rows['legacy-key'] = {
      'task_id': 'legacy-key',
      'title': 'Mapped task',
      'due_date': _day.toIso8601String(),
      'done': true,
    };
    await first.connectCloudSync(_token);
    var saved = _saved(first).single;
    expect(saved.id, 'local-mapped');
    expect(saved.description, 'My notes');
    expect(saved.category, 'Work');
    expect(saved.priority, 'High');
    expect(saved.estimatedMinutes, 35);
    expect(saved.repeatFrequency, 'Weekly');
    expect(saved.steps!.single.id, 'kept-step');
    expect(saved.done, isTrue);

    cloud.rows['legacy-key']!.addAll({
      'description': '',
      'category': 'Personal',
      'priority': 'Medium',
      'estimated_minutes': 0,
      'done': false,
      'delegated_to': null,
      'steps': <Object>[],
    });
    await first.pullCloudTasks();
    await first.pullCloudTasks();
    saved = _saved(first).single;
    expect(saved.description, isEmpty);
    expect(saved.category, 'Personal');
    expect(saved.priority, 'Medium');
    expect(saved.estimatedMinutes, 0);
    expect(saved.done, isFalse);
    expect(saved.delegatedTo, isNull);
    expect(saved.steps, isEmpty);
    expect(saved.repeatFrequency, 'Weekly');
  });

  test(
      'R05 applies valid records alongside unresolved records and retries corrected rows',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final matched = Task(
        id: 'known-local',
        legacyCloudId: 'legacy-date',
        task: 'Known day',
        description: 'Keep local',
        dueDate: _day);
    await first.addTask(_day, matched);
    cloud.rows['legacy-date'] = {
      'task_id': 'legacy-date',
      'title': 'Known day',
      'start_time': '14:30',
    };
    cloud.rows['bad-date'] = {
      'task_id': 'bad-date',
      'title': 'Missing day',
      'start_time': '09:00',
    };
    final valid = Task(id: 'valid-row', task: 'Valid row', dueDate: _day);
    cloud.rows[valid.id] = ApiClient.taskToPayload(valid);
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connectedWithIssues);
    expect(first.cloudSyncIssueCount, 1);
    expect(_saved(first).map((task) => task.id).toSet(),
        {'known-local', 'valid-row'});
    final recovered =
        _saved(first).singleWhere((task) => task.id == 'known-local');
    expect(
        recovered.dueDate, DateTime(_day.year, _day.month, _day.day, 14, 30));
    expect(recovered.description, 'Keep local');
    expect(cloud.rows['bad-date'], isNotNull);

    cloud.rows['bad-date']!['due_date'] = _day.toIso8601String();
    await first.pullCloudTasks();
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    expect(_saved(first).map((task) => task.id).toSet(),
        {'known-local', 'valid-row', 'bad-date'});
  });

  test(
      'R03 reconciles a remote delete after outage and restart only on a complete owner snapshot',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task =
        Task(id: 'remote-deletion', task: 'Delete remotely', dueDate: _day);
    cloud.rows[task.id] = ApiClient.taskToPayload(task);
    final local =
        Task(id: 'never-uploaded', task: 'Keep local only', dueDate: _day);
    await second.addTask(_day, local);
    await first.connectCloudSync(_token);
    await second.connectCloudSync(_token);
    final api = ApiClient(baseUrl: cloud.api, accessToken: _token);
    addTearDown(api.close);

    cloud.unavailable = true;
    // A separate authorized client deletes while this client's reads fail.
    await api.deleteTask(task);
    cloud.notify('task_deleted', {'task_id': task.id});
    cloud.notify('task_deleted', {'task_id': task.id});
    await _until(() => second.cloudSyncState.value == CloudSyncState.failed);
    await second.disconnectCloudSync();
    await Hive.box<List>('client_b').close();
    await second.init();

    cloud.unavailable = false;
    cloud.completeSnapshot = false;
    await second.connectCloudSync(_token);
    expect(_saved(second).map((task) => task.id).toSet(), {local.id, task.id});
    cloud.completeSnapshot = true;
    cloud.snapshotStatus = 206;
    await second.pullCloudTasks();
    expect(_saved(second).map((task) => task.id).toSet(), {local.id, task.id});
    cloud.snapshotStatus = 200;
    cloud.snapshotOwner = 'another-owner';
    await second.pullCloudTasks();
    expect(second.cloudSyncState.value, CloudSyncState.failed);
    expect(_saved(second).map((task) => task.id).toSet(), {local.id, task.id});
    cloud.snapshotOwner = 'fixture-owner';
    // An undated record makes the snapshot unsafe for deletion inference.
    cloud.rows['malformed'] = {'task_id': 'malformed', 'title': 'Unknown date'};
    cloud.rows['known-good'] = ApiClient.taskToPayload(
        Task(id: 'known-good', task: 'Valid row', dueDate: _day));
    await second.connectCloudSync(_token);
    expect(second.cloudSyncState.value, CloudSyncState.connectedWithIssues);
    expect(_saved(second).map((task) => task.id), contains(task.id));
    cloud.rows.remove('malformed');
    await second.pullCloudTasks();
    expect(_saved(second).map((task) => task.id).toSet(),
        {local.id, 'known-good'});

    cloud.rows[task.id] = ApiClient.taskToPayload(task);
    cloud.notify('task_deleted', {'task_id': task.id});
    await second.pullCloudTasks();
    expect(_saved(second).where((entry) => entry.id == task.id), hasLength(1));
  });

  test(
      'R03 retains a pending local edit without resurrecting a remotely deleted task',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task =
        Task(id: 'stale-edit', task: 'Previously synced', dueDate: _day);
    cloud.rows[task.id] = ApiClient.taskToPayload(task);
    await first.connectCloudSync(_token);
    await first.disconnectCloudSync();
    final original = _saved(first).single;
    await first.saveTaskChanges(
        original, original.copyWith(description: 'Keep my edit'));
    cloud.deleteBeforePut.add(task.id);
    // Delete after GET gives an out-of-order update race. The conditional
    // PUT returns 404, and another reconnect must not try POST.
    await first.connectCloudSync(_token);
    expect(cloud.rows.containsKey(task.id), isFalse);
    expect(first.cloudSyncState.value, CloudSyncState.connectedWithIssues);
    expect(_saved(first).single.description, 'Keep my edit');
    await first.disconnectCloudSync();
    await Hive.box<List>('client_a').close();
    await first.init();
    await first.connectCloudSync(_token);
    expect(cloud.rows.containsKey(task.id), isFalse);
    expect(_saved(first).single.description, 'Keep my edit');
    expect(first.cloudSyncState.value, CloudSyncState.connectedWithIssues);
  });

  test(
      'R04 persists every recurring occurrence and retries only the failed upload',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final one = Task(
        id: 'series-a',
        task: 'Old series',
        dueDate: _day,
        repeatTask: true,
        repeatFrequency: 'Daily',
        done: true,
        status: 'Completed');
    final two = one.copyWith(
        id: 'series-b',
        dueDate: _day.add(const Duration(days: 1)),
        done: false,
        status: 'Not Started');
    for (final task in [one, two]) {
      cloud.rows[task.id] = ApiClient.taskToPayload(task);
    }
    await first.connectCloudSync(_token);
    await second.connectCloudSync(_token);
    final original = _saved(first).singleWhere((task) => task.id == one.id);
    cloud.unavailableWrites.add(two.id);
    await first.saveTaskChanges(
        original, original.copyWith(task: 'Renamed series'));
    await first.pullCloudTasks();
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(cloud.rows[one.id]!['title'], 'Renamed series');
    expect(cloud.rows[two.id]!['title'], 'Old series');
    expect(_saved(first).singleWhere((task) => task.id == two.id).task,
        'Renamed series');

    await Hive.box<List>('client_a').close();
    await first.init();
    cloud.unavailableWrites.clear();
    await first.connectCloudSync(_token);
    await second.pullCloudTasks();
    for (final id in [one.id, two.id]) {
      final received = _saved(second).singleWhere((task) => task.id == id);
      expect(received.task, 'Renamed series');
      expect(received.done, id == one.id);
    }
    expect(cloud.successfulWrites.where((id) => id == one.id), hasLength(1));
    expect(cloud.successfulWrites.where((id) => id == two.id), hasLength(1));
    await second.setTaskOccurrenceCompleted(
        _saved(second).singleWhere((task) => task.id == two.id),
        two.dueDate,
        true);
    await second.pullCloudTasks();
    await first.pullCloudTasks();
    expect(_saved(first).singleWhere((task) => task.id == one.id).dueDate,
        one.dueDate);
    expect(_saved(first).singleWhere((task) => task.id == two.id).done, isTrue);
  });

  test(
      'R06 receives the canonical schedule date and time through retries and restart',
      () async {
    await initialize();
    addTearDown(cleanUp);
    final task = Task(
        id: 'schedule',
        task: 'Scheduled',
        description: 'Retain',
        dueDate: _day,
        estimatedMinutes: 30);
    cloud.rows[task.id] = ApiClient.taskToPayload(task);
    await second.connectCloudSync(_token);
    final api = ApiClient(baseUrl: cloud.api, accessToken: _token);
    addTearDown(api.close);
    final updated = await api.updateTaskTime(
        taskId: task.id,
        title: task.task,
        startTime: '14:30',
        endTime: '15:00');
    expect((updated['task'] as Map)['due_date'],
        DateTime(_day.year, _day.month, _day.day, 14, 30).toIso8601String());
    await second.pullCloudTasks();
    expect(_saved(second).single.dueDate.hour, 14);
    expect(_saved(second).single.dueDate.minute, 30);
    cloud.rows[task.id]!['due_date'] = '2026-12-11T00:15:00+05:30';
    cloud.notify('schedule_changed', {'task_id': task.id});
    await second.pullCloudTasks();
    await second.disconnectCloudSync();
    await Hive.box<List>('client_b').close();
    await second.init();
    final saved = _saved(second).single;
    final instant = DateTime.parse('2026-12-10T18:45:00Z');
    expect(saved.dueDate, instant.toLocal());
    expect(
        DateTime.parse(ApiClient.taskToPayload(saved)['due_date'] as String)
            .isAtSameMomentAs(instant),
        isTrue);
    expect(saved.description, 'Retain');
  });

  test('an unacknowledged WebSocket times out and can be retried', () async {
    await initialize();
    addTearDown(cleanUp);
    await first.addTask(_day, Task(task: 'Available offline', dueDate: _day));
    cloud.withholdAuthentication = true;
    await expectLater(
        first.connectCloudSync(_token), throwsA(isA<CloudSyncException>()));
    expect(first.cloudSyncState.value, CloudSyncState.failed);
    expect(cloud.getRequests, 0);
    expect(_saved(first).single.task, 'Available offline');
    cloud.withholdAuthentication = false;
    await first.connectCloudSync(_token);
    expect(first.cloudSyncState.value, CloudSyncState.connected);
    expect(cloud.maxSockets, 1);
  });

  testWidgets('Settings explains and retries a failed secure credential write',
      (tester) async {
    final credentials = _TestCredentialStore()..rejectWrites = true;
    await tester.runAsync(() async {
      await initialize();
      first = cloud.client('client_a', credentialStore: credentials);
      await first.init();
      await first.connectCloudSync(_token);
    });
    addTearDown(cleanUp);
    await tester.pumpWidget(MaterialApp(home: SettingsView(service: first)));
    final retry = find.text('Retry saving sync token');
    await tester.scrollUntilVisible(find.text('Cloud sync'), 350);
    expect(retry, findsOneWidget);
    expect(find.textContaining('Could not save the sync token securely'),
        findsOneWidget);
    expect(find.text('Connected and synchronized'), findsNothing);
    expect(find.textContaining(_token), findsNothing);
    expect(credentials.writeAttempts, 1);
    final sessionChecks = cloud.sessionRequests;

    credentials.rejectWrites = false;
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(retry);
      await _until(() => credentials.credential != null);
    });
    await tester.pumpAndSettle();
    expect(credentials.writeAttempts, 2);
    expect(cloud.sessionRequests, sessionChecks);
    expect(cloud.maxSockets, 1);
    expect(find.text('Connected and synchronized'), findsOneWidget);
    expect(retry, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await first.disconnectCloudSync(forgetStoredCredential: false);
      await Hive.box<List>('client_a').close();
      first = cloud.client('client_a', credentialStore: credentials);
      await first.init();
      await first.cloudSessionRestoration;
    });
    expect(
        first.cloudSyncCredentialState.value, CloudSyncCredentialState.saved);
    expect(cloud.sessionRequests, sessionChecks + 1);
    expect(credentials.writeAttempts, 2);
  });

  testWidgets(
      'Settings displays a retry after an initial 503 and success on retry',
      (tester) async {
    await tester.runAsync(initialize);
    addTearDown(cleanUp);
    cloud.unavailable = true;
    await tester.pumpWidget(MaterialApp(home: SettingsView(service: first)));
    final connect = find.text('Cloud sync');
    await tester.scrollUntilVisible(connect, 350);
    await tester.pumpAndSettle();
    Future<void> enterToken(Finder tile) async {
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), _token);
      await tester.tap(find.text('Connect'));
      await tester.pump();
    }

    await tester.runAsync(() async {
      await enterToken(connect);
      await _until(() => first.cloudSyncState.value == CloudSyncState.failed);
    });
    await tester.pumpAndSettle();
    final retry = find.text('Retry cloud sync');
    expect(retry, findsOneWidget);
    expect(find.textContaining('temporarily unavailable'), findsOneWidget);
    expect(find.textContaining('connected and synchronized'), findsNothing);
    cloud.unavailable = false;
    await tester.runAsync(() async {
      await enterToken(retry);
      await _until(
          () => first.cloudSyncState.value == CloudSyncState.connected);
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Connected for this session'), findsOneWidget);
    expect(retry, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}

List<Task> _saved(HiveService service) => service
    .getAllTasksByDate()
    .values
    .expand((tasks) => tasks)
    .where((task) => !service.isDailyJournalTask(task))
    .toList();

Future<void> _until(bool Function() ready) async {
  final clock = Stopwatch()..start();
  while (!ready() && clock.elapsed < const Duration(seconds: 6)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(ready(), isTrue);
}

class _TestCredentialStore implements CloudSyncCredentialStore {
  CloudSyncCredential? credential;
  bool rejectWrites = false;
  bool rejectClears = false;
  int writeAttempts = 0;

  @override
  Future<CloudSyncCredential?> read() async => credential;

  @override
  Future<void> write(CloudSyncCredential value) async {
    writeAttempts++;
    if (rejectWrites) throw StateError('Injected secure storage failure');
    credential = value;
  }

  @override
  Future<void> clear() async {
    if (rejectClears) throw StateError('Injected secure deletion failure');
    credential = null;
  }
}

class _ControlledCloud {
  _ControlledCloud(this.server);

  final HttpServer server;
  final sockets = <WebSocket>{};
  final rows = <String, Map<String, dynamic>>{};
  bool unavailable = false;
  bool invalidWriteAcknowledgement = false;
  bool rejectCommittedCreateOnce = false;
  bool legacyCreateAcknowledgement = false;
  bool completeSnapshot = true;
  bool pagedSnapshots = false;
  String? pageFault;
  int pagedRequests = 0;
  Completer<void>? continuationArrived;
  Completer<void>? releaseContinuation;
  bool legacySnapshot = false;
  bool guardedDeletesSupported = true;
  int snapshotStatus = 200;
  String? retryAfter;
  bool malformedSnapshot = false;
  String sessionOwner = 'fixture-owner';
  String snapshotOwner = 'fixture-owner';
  final unavailableWrites = <String>{};
  final oversizedWrites = <String>{};
  final deleteBeforePut = <String>{};
  final successfulWrites = <String>[];
  bool withholdAuthentication = false;
  bool respondToHeartbeat = true;
  bool tokenRevoked = false;
  int sessionRequests = 0;
  int getRequests = 0;
  int deleteRequests = 0;
  int recordSequence = 0;
  int writeRevision = 0;
  int maxSockets = 0;
  Completer<void>? nextSnapshotArrived;
  Completer<void>? releaseNextSnapshot;
  Completer<void>? nextWriteArrived;
  Completer<void>? releaseNextWrite;
  Map<String, dynamic>? editAfterNextWrite;

  String get api => 'http://127.0.0.1:${server.port}';

  String nextRecordId() =>
      (++recordSequence).toRadixString(16).padLeft(24, '0');

  void seed(Task task) {
    rows[task.id] = {
      ...ApiClient.taskToPayload(task),
      '_id': nextRecordId(),
      'updated_at': '2026-12-10T09:00:00Z',
    };
  }

  static Future<_ControlledCloud> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _ControlledCloud(server);
    server.listen(fixture._handle);
    return fixture;
  }

  HiveService client(String name,
          {bool enabled = true, CloudSyncCredentialStore? credentialStore}) =>
      HiveService.forTesting(
        boxName: name,
        apiBaseUrl: api,
        webSocketUrl: 'ws://127.0.0.1:${server.port}/ws',
        cloudSyncAvailable: enabled,
        credentialStore: credentialStore,
      );

  void notify(String event, Map<String, dynamic> data) {
    for (final socket in sockets) {
      socket.add(jsonEncode({'event': event, 'data': data}));
    }
  }

  Future<void> _handle(HttpRequest request) async {
    if (request.uri.path == '/ws') {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((frame) {
        final data = jsonDecode(frame as String) as Map;
        if (data['event'] == 'authenticate' && data['token'] == _token) {
          sockets.add(socket);
          if (sockets.length > maxSockets) maxSockets = sockets.length;
          if (!withholdAuthentication) {
            socket.add(jsonEncode({'event': 'authenticated', 'data': {}}));
          }
        } else if (data['event'] == 'ping' && sockets.contains(socket)) {
          if (respondToHeartbeat) {
            socket.add(jsonEncode({'event': 'pong', 'data': {}}));
          }
        } else {
          unawaited(socket.close(1008));
        }
      }, onDone: () => sockets.remove(socket));
      return;
    }
    final response = request.response;
    response.headers.contentType = ContentType.json;
    Object data = <String, Object>{};
    if (request.uri.path == '/sync/session') sessionRequests++;
    if (tokenRevoked ||
        request.headers.value('authorization') != 'Bearer $_token') {
      response.statusCode = 401;
    } else if (request.uri.path == '/sync/session') {
      data = {
        'user_id': sessionOwner,
        if (pagedSnapshots) 'task_snapshot_version': 2
      };
    } else if (request.uri.path == '/sync/v2/task-snapshot') {
      pagedRequests++;
      final offset = int.parse(request.uri.queryParameters['cursor'] ?? '0');
      final keys = rows.keys.toList()..sort();
      final selected = keys.skip(offset).take(2).toList();
      final complete = offset + selected.length == keys.length;
      var pageRows = [
        for (final key in selected) {...rows[key]!, 'user_id': snapshotOwner}
      ];
      var page = offset ~/ 2;
      if (offset > 0) {
        if (releaseContinuation case final release?) {
          releaseContinuation = null;
          continuationArrived?.complete();
          await release.future;
        }
        switch (pageFault) {
          case 'network':
            final socket = await response.detachSocket(writeHeaders: false);
            socket.destroy();
            return;
          case 'duplicate':
            pageRows = [
              {...rows[keys.first]!, 'user_id': snapshotOwner}
            ];
          case 'missing':
            page++;
          case 'wrong-owner':
            pageRows.first['user_id'] = 'other-owner';
          case 'bad-record':
            pageRows.first['title'] = 5;
          case 'invalidate-once':
            pageFault = null;
            response.statusCode = 409;
          case 'task-too-large':
            response.statusCode = 413;
            response.headers.set(
                'X-Momentum-Task-Recovery', 'oid-000000000000000000000001');
            response
                .write(jsonEncode({'detail': 'Task exceeds the size limit.'}));
            await response.close();
            return;
        }
      }
      data = {
        'user_id': snapshotOwner,
        'snapshot_id': 'test-snapshot',
        'revision': 1,
        'page': page,
        'offset': offset,
        'total': keys.length,
        'complete': complete,
        'next_cursor': complete ? null : '${offset + selected.length}',
        'tasks': pageRows,
      };
    } else if (request.method == 'DELETE') {
      deleteRequests++;
      final segments = request.uri.pathSegments;
      final guarded = segments.length == 3 && segments.last == 'revision';
      final id = segments[1];
      final row = rows[id];
      final query = request.uri.queryParameters;
      if (guarded && !guardedDeletesSupported) {
        response.statusCode = 404;
      } else if (guarded &&
          row != null &&
          (query['expected_updated_at'] != row['updated_at'] ||
              query['expected_record_id'] != row['_id'] ||
              (row['entity_id'] != null &&
                  query['entity_id'] != row['entity_id']))) {
        response.statusCode = 409;
      } else {
        if (rows.remove(id) != null) {
          notify('task_deleted', {'task_id': id});
        } else if (!guarded) {
          response.statusCode = 404;
        }
        data = {'task_id': id};
      }
    } else if (unavailable) {
      if (request.method == 'GET') getRequests++;
      response.statusCode = 503;
      data = {'detail': 'Fixture outage'};
    } else if (request.method == 'GET') {
      getRequests++;
      response.statusCode = snapshotStatus;
      if (malformedSnapshot) {
        response.write('{');
        await response.close();
        return;
      }
      if (retryAfter case final value?) {
        response.headers.set('retry-after', value);
      }
      data =
          !legacySnapshot && request.uri.queryParameters['snapshot'] == 'true'
              ? {
                  'user_id': snapshotOwner,
                  'complete': completeSnapshot,
                  'tasks': rows.values.toList()
                }
              : rows.values.toList();
      if (releaseNextSnapshot case final release?) {
        releaseNextSnapshot = null;
        nextSnapshotArrived?.complete();
        nextSnapshotArrived = null;
        await release.future;
      }
    } else {
      final body = (jsonDecode(await utf8.decoder.bind(request).join()) as Map)
          .cast<String, dynamic>();
      final release = releaseNextWrite;
      if (release != null) {
        releaseNextWrite = null;
        nextWriteArrived?.complete();
        await release.future;
      }
      final segments = request.uri.pathSegments;
      final guarded = segments.length == 3 && segments.last == 'revision';
      final id =
          request.method == 'POST' ? body['task_id'] as String : segments[1];
      if (request.method == 'PUT' && deleteBeforePut.remove(id)) {
        rows.remove(id);
        notify('task_deleted', {'task_id': id});
      }
      final existing = rows[id];
      if (unavailableWrites.contains(id)) {
        response.statusCode = 503;
      } else if (oversizedWrites.contains(id)) {
        response.statusCode = 413;
      } else if (request.method == 'PUT' && existing == null) {
        response.statusCode = 404;
      } else if (guarded &&
          (request.uri.queryParameters['expected_record_id'] !=
                  existing?['_id'] ||
              request.uri.queryParameters['expected_updated_at'] !=
                  existing?['updated_at'])) {
        response.statusCode = 409;
      } else if (existing?['entity_id'] != null &&
          body['entity_id'] != null &&
          existing!['entity_id'] != body['entity_id']) {
        response.statusCode = 409;
      } else {
        final merged = {...?existing, ...body};
        merged['_id'] ??= nextRecordId();
        merged['updated_at'] =
            DateTime.utc(2026, 12, 11, 0, 0, 0, 0, ++writeRevision)
                .toIso8601String();
        // Model the canonical schedule patch supplied by the real API.
        if (body['due_date'] == null &&
            body['start_time'] is String &&
            existing?['due_date'] is String) {
          final day = (existing!['due_date'] as String).split('T').first;
          merged['due_date'] =
              DateTime.parse("$day" "T${body['start_time']}:00")
                  .toIso8601String();
        }
        rows[id] = merged;
        successfulWrites.add(id);
        if (request.method == 'POST' && rejectCommittedCreateOnce) {
          rejectCommittedCreateOnce = false;
          tokenRevoked = true;
          response.statusCode = HttpStatus.unauthorized;
          response.write(jsonEncode({'detail': 'Invalid sync credentials'}));
          await response.close();
          return;
        }
        // Older servers can send only changed fields. The client refreshes
        // canonical data through GET instead of decoding this patch as a Task.
        notify(request.method == 'PUT' ? 'task_completed' : 'task_updated',
            {'task_id': id, ...body});
        final edit = editAfterNextWrite;
        if (edit != null) {
          editAfterNextWrite = null;
          rows[id] = {
            ...merged,
            ...edit,
            'updated_at': '2026-12-11T00:01:00.000Z',
          };
        }
        data = invalidWriteAcknowledgement
            ? {'unexpected': true}
            : {
                'task': legacyCreateAcknowledgement ? rows[id]! : merged,
                if (request.method == 'POST' && !legacyCreateAcknowledgement)
                  'created': existing == null,
              };
      }
    }
    response.write(jsonEncode(data));
    await response.close();
  }

  Future<void> close() async {
    for (final socket in sockets.toList()) {
      await socket.close();
    }
    await server.close(force: true);
  }
}
