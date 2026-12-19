import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:momentum/constants/dashboard_themes.dart';
import 'package:momentum/main.dart' show MyApp;
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/journey_entry.dart';
import 'package:momentum/models/magic_focus_checkpoint.dart';
import 'package:momentum/models/motivation_motto.dart';
import 'package:momentum/models/reward_money.dart';
import 'package:momentum/models/task_estimate.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/models/user_profile.dart';
import 'package:momentum/services/cloud_sync_credentials.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:path_provider/path_provider.dart';

import 'android_upgrade_manifest.dart';

const stage = String.fromEnvironment('MOMENTUM_UPGRADE_FIXTURE');
const packageId = 'com.example.momentum.upgrade';
const taskId = 'qa-upgrade-task';
const note = 'Synthetic offline edit';
final day = DateTime(2025, 4, 2);
final credential = CloudSyncCredential(
  apiBaseUrl: 'https://invalid.invalid',
  webSocketUrl: 'wss://invalid.invalid/ws',
  owner: 'synthetic-upgrade-owner',
  token: 'synthetic-upgrade-token',
  expiresAt: DateTime.utc(2099, 1, 1),
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  require(Platform.isAndroid && const {'A', 'B', 'C'}.contains(stage),
      'Android and a QA stage are required');
  final directory = await getApplicationDocumentsDirectory();
  require(
      directory.path.split('/').contains(packageId), 'isolated application ID');

  final baselineFile = File('${directory.path}/upgrade-manifest.json');
  final cache = await getTemporaryDirectory();
  final credentials = platformCloudSyncCredentialStore()!;
  final storage = HiveService.instance;
  require(!storage.cloudSyncAvailable, 'cloud sync must stay off');
  Hive.init(directory.path);
  await storage.init(storagePath: directory.path);
  final box = Hive.box<List>(storage.boxName);
  final migrated = stage != 'A';
  if (migrated) {
    require(await baselineFile.exists(), 'original manifest is present');
    for (final kind in ['schema-4', 'attachments-v1']) {
      require(await File('${box.path}.before-$kind.backup').length() > 0,
          'original $kind backup is present');
    }
  } else {
    require(!await baselineFile.exists(), 'stage A requires a fresh install');
    await seed(storage, box, cache);
    await credentials.write(credential);
  }
  await verifyCredential(credentials);

  final result = await UpgradeManifest.capture(storage, box,
      cache: cache, migrated: migrated, rankDate: day);
  final baseline = migrated
      ? UpgradeManifest.fromJson(await baselineFile.readAsString())
      : result;
  result.verifyAgainst(baseline, expectedSchema: migrated ? 5 : 4);
  if (!migrated) {
    await baselineFile.writeAsString(baseline.toJson(), flush: true);
  }

  var frameworkError = false;
  final reportFrameworkError = FlutterError.onError;
  FlutterError.onError = (details) {
    frameworkError = true;
    reportFrameworkError?.call(details);
  };
  runApp(MyApp(hiveService: storage));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    require(!frameworkError, 'first app frame rendered successfully');
    // Publish an integrity digest and counts. Raw records and credentials stay
    // inside the isolated sandbox.
    debugPrint('MOMENTUM_UPGRADE_FIXTURE $stage PASS ${jsonEncode({
          'schema': result.schema,
          'before_schema': baseline.schema,
          'content_sha256': result.digest,
          'counts': result.counts,
          'secure_credential_verified': true,
        })}');
  });
}

Future<void> verifyCredential(CloudSyncCredentialStore store) async {
  final stored = await store.read();
  require(
      stored != null &&
          stored.apiBaseUrl == credential.apiBaseUrl &&
          stored.webSocketUrl == credential.webSocketUrl &&
          stored.owner == credential.owner &&
          stored.token == credential.token &&
          stored.expiresAt == credential.expiresAt,
      'synthetic credential survived in the Android secure store');
}

Future<void> seed(HiveService storage, Box<List> box, Directory cache) async {
  final portrait = await createImage(cache, 1);
  final gallery = await createImage(cache, 2);
  final cover = await createImage(cache, 3);
  await box
      .put('__meta_cloud_account__', [credential.apiBaseUrl, credential.owner]);
  final task = Task(
    id: taskId,
    task: 'Synthetic upgrade task',
    description: note,
    dueDate: day,
    category: 'Upgrade QA',
    priority: 'High',
    delegatedTo: 'Synthetic delegate',
    urgent: true,
    important: true,
    estimatedMinutes: 47,
    hourSlot: 9,
    colorValue: 0xFF243890,
    legacyCloudId: 'qa-upgrade-original-slug',
    magicEstimate: const TaskEstimate(
      low: 30,
      likely: 47,
      high: 75,
      assumptions: 'Two related steps',
      uncertainty: 'Review may take longer',
      overridden: true,
    ),
    steps: [
      TaskStep(
        id: 'qa-parent-step',
        name: 'Synthetic completed subtask',
        status: 'Completed',
        minutes: 18,
        urgent: true,
        actualMinutes: 16,
        completedAt: day.add(const Duration(hours: 9)),
      ),
      TaskStep(
        id: 'qa-child-step',
        parentId: 'qa-parent-step',
        name: 'Synthetic nested subtask',
        description: 'Follow the parent',
        minutes: 29,
        important: true,
      ),
    ],
  );
  await storage.addTask(day, task);
  final removed = Task(
      id: 'qa-upgrade-deleted', task: 'Synthetic pending delete', dueDate: day);
  await box.put('__cloud_pending__${removed.id}', [
    true,
    removed,
    removed,
    '2025-04-02T09:00:00.000Z',
    'qa-remote-record',
  ]);
  await box.put('__meta_known_cloud_tasks__', [
    [removed.id, removed.id, '2025-04-02T09:00:00.000Z', 'qa-remote-record'],
  ]);

  await storage.saveMagicInputDraft('upgrade',
      tool: 'Rewrite',
      title: 'Synthetic draft',
      input: 'Synthetic Magic Todo',
      background: 'Review the nested step');
  await storage.saveMagicFocus(
    const MagicFocusCheckpoint(
      sessionId: 'qa-focus-session',
      taskId: taskId,
      itemId: 'qa-child-step',
      elapsedSeconds: 827,
      skippedIds: ['qa-parent-step'],
    ),
    expectedSessionId: null,
  );
  await storage.saveJournalDraft(day, 'Synthetic draft journal', 'Good');
  await storage.saveJournalEntry(JournalEntry(
    date: day,
    mood: 'Good',
    reflection: 'Synthetic journal reflection',
    completedTasks: 0,
    totalTasks: 1,
    productivityScore: 0,
  ));
  await storage.saveUserProfile(UserProfile.defaults(fullName: 'Synthetic User')
      .copyWith(
          nickname: 'Upgrade QA',
          bio: 'Synthetic profile content',
          occupation: 'Tester',
          birthday: '01/01/2000',
          profilePhotoPath: portrait,
          photoHistory: [gallery]));
  await storage.saveJourneyEntry(JourneyEntry(
    id: 'qa-journey',
    date: day,
    type: 'Reflection',
    title: 'Synthetic timeline',
    description: 'Checkpoint from the previous version',
    colorValue: 0xFF284A72,
    relatedTaskName: task.task,
    imageUrl: gallery,
  ));
  final goal = RewardGoal(
    id: 'qa-reward',
    name: 'Synthetic reward goal',
    imagePath: portrait,
    targetAmountRupees: 250,
    savedAmountRupees: 65,
    description: 'Synthetic budget for a purchase',
    deadline: day.add(const Duration(days: 30)),
    createdAt: day,
    images: [
      RewardGoalImage(path: gallery, caption: 'Goal gallery', dateAdded: day),
    ],
    milestones: [
      RewardGoalMilestone(
          id: 'qa-milestone',
          percent: 25,
          title: 'Quarter funded',
          imagePath: cover,
          bonusPoints: 12),
    ],
  );
  await box.put('__reward_goal__${goal.id}', goal.toStorageList());
  final funding = RewardLedgerEntry(
    id: 'qa-funding',
    date: day,
    type: RewardLedgerEntry.typeGoalFunding,
    amountRupees: 65,
    reason: 'Synthetic funding operation',
    goalId: goal.id,
    goalName: goal.name,
    balanceAfter: 5,
  );
  await box.put('__reward_ledger__${funding.id}', funding.toStorageList());
  final instruction = InstructionRule(
    id: 'qa-instruction',
    name: 'Synthetic daily instruction',
    linkedTask: task.task,
    linkedPhase: 'Synthetic nested subtask',
    description: 'Repeat at every occurrence',
    createdAt: day.subtract(const Duration(days: 3)),
    imagePaths: [gallery],
    coverImagePath: cover,
    options: [
      InstructionOption(
          id: 'qa-option',
          name: 'Take a break',
          bonusPoints: 5,
          pointsEarned: 2,
          imagePaths: [portrait],
          coverImagePath: cover),
    ],
    history: [
      InstructionHistoryEntry(
          date: day,
          status: InstructionHistoryEntry.statusFollowed,
          note: 'Completed after the first step',
          optionId: 'qa-option',
          optionName: 'Take a break'),
      InstructionHistoryEntry(
          date: day.subtract(const Duration(days: 1)),
          status: InstructionHistoryEntry.statusFollowed,
          note: 'Earlier streak entry'),
    ],
  );
  await box.put(
      '__instruction__${instruction.id}', instruction.toStorageList());
  await storage.saveMotivationMotto(MotivationMotto(
    id: 'qa-motto',
    quote: 'Synthetic small wins',
    description: 'Retained across cold launches',
    author: 'Synthetic author',
    favorite: true,
    createdAt: day,
  ));
  await storage.setStartScreen(1);
  await storage.addCategory('Upgrade QA');
  await storage.addDelegate('Synthetic delegate');
  await storage.setFollowSystemTheme(false);
  await storage.setDashboardTheme(DashboardThemeType.dark);
  await storage.setDashboardPalette(DashboardPaletteType.midnightNavy);
  await storage.setAdaptiveColors(false);
  await box.put('__qa_unknown_legacy_record__', [
    'legacy-extension',
    {
      'label': 'Retain unrecognized data',
      'fields': [7, true, null]
    },
  ]);

  // Seed history in date buckets, using stable IDs and one recurring series.
  await box.putAll({
    for (var offset = 1; offset <= 60; offset++)
      day.subtract(Duration(days: offset)).toIso8601String().split('T').first:
          historyForDay(offset),
  });
  await storage.refreshProductivitySnapshotsFromTasks();
  // Stage A uses this source tree with a deliberately older schema marker.
  await box.put(schemaVersionKey, [4]);
  await box.flush();
}

List<Task> historyForDay(int offset) {
  final date = day.subtract(Duration(days: offset));
  return [
    Task(
      id: 'qa-habit-$offset',
      task: 'Synthetic daily habit',
      category: 'Health',
      dueDate: date,
      repeatTask: true,
      repeatFrequency: 'Daily',
      recurringSeriesId: 'qa-habit-series',
      done: offset % 7 != 0,
      status: offset % 7 == 0 ? 'Not Started' : 'Completed',
      estimatedMinutes: 11,
    ),
    for (var slot = 0; slot < 24; slot++)
      Task(
        id: 'qa-history-$offset-$slot',
        task: 'Synthetic past task $offset $slot',
        description: 'Synthetic historical notes for slot $slot',
        dueDate: date,
        done: true,
        status: 'Completed',
        estimatedMinutes: slot + 1,
      ),
  ];
}

Future<String> createImage(Directory cache, int seed) async {
  const size = 256;
  final random = Random(seed);
  final pixels = Uint8List(size * size * 4);
  for (var offset = 0; offset < pixels.length; offset += 4) {
    pixels[offset] = random.nextInt(256);
    pixels[offset + 1] = random.nextInt(256);
    pixels[offset + 2] = random.nextInt(256);
    pixels[offset + 3] = 255;
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
  final descriptor = ui.ImageDescriptor.raw(buffer,
      width: size, height: size, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await descriptor.instantiateCodec();
  try {
    final frame = await codec.getNextFrame();
    try {
      final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      final destination = File(
          '${cache.path}${Platform.pathSeparator}qa-upgrade-attachment-$seed.png');
      await destination.writeAsBytes(png!.buffer.asUint8List(), flush: true);
      return destination.path;
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
  }
}
