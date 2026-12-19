import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:momentum/main.dart' show MyApp;
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/journal_entry.dart';
import 'package:momentum/models/reward_money.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/models/user_profile.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:path_provider/path_provider.dart';

const stage = String.fromEnvironment('MOMENTUM_UPGRADE_FIXTURE');
const packageId = 'com.example.momentum.upgrade';
const markerKey = '__qa_upgrade_fixture__';
const taskId = 'upgrade-task';
const fixtureBytes = [42, 121, 6, 7];
final day = DateTime(2025, 4, 2);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isAndroid || !const {'A', 'B', 'C'}.contains(stage)) {
    throw StateError('The upgrade fixture requires Android and a test stage.');
  }
  final directory = await getApplicationDocumentsDirectory();
  if (!directory.path.split('/').contains(packageId)) {
    throw StateError(
        'The upgrade fixture requires its isolated application ID.');
  }

  await Hive.initFlutter();
  final storage = HiveService.instance;
  await storage.init();
  final box = Hive.box<List>(storage.boxName);
  require(!storage.cloudSyncAvailable, 'Cloud sync must stay off');
  if (stage == 'A') {
    require(!box.containsKey(markerKey), 'Stage A requires a fresh install');
    await seed(storage, box, await getTemporaryDirectory());
  }
  await verify(storage, box, migrated: stage != 'A');
  runApp(MyApp(hiveService: storage));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    debugPrint('MOMENTUM_UPGRADE_FIXTURE $stage PASS');
  });
}

Future<void> seed(HiveService storage, Box<List> box, Directory cache) async {
  final photo = await File('${cache.path}/upgrade-fixture-image')
      .writeAsBytes(fixtureBytes, flush: true);
  // The synthetic owner has no credentials or contactable backend.
  await box.put('__meta_cloud_account__', ['https://invalid.invalid', 'qa']);
  await storage.addTask(
      day,
      Task(
        id: taskId,
        task: 'Synthetic upgrade task',
        description: 'Edit while sync is disabled',
        dueDate: day,
        steps: [TaskStep(id: 'upgrade-step', name: 'Synthetic subtask')],
      ));
  await storage.saveMagicInputDraft('upgrade',
      tool: 'Rewrite',
      title: 'Draft',
      input: 'Synthetic Magic Todo',
      background: '');
  await storage.saveJournalEntry(JournalEntry(
    date: day,
    mood: 'Good',
    reflection: 'Synthetic journal reflection',
    completedTasks: 0,
    totalTasks: 1,
    productivityScore: 0,
  ));
  await storage.saveUserProfile(UserProfile.defaults(fullName: 'Synthetic User')
      .copyWith(profilePhotoPath: photo.path));
  await storage.saveRewardGoal(RewardGoal(
    id: 'upgrade-reward',
    name: 'Synthetic reward goal',
    imagePath: photo.path,
    targetAmountRupees: 250,
    createdAt: day,
  ));
  await storage.saveInstruction(InstructionRule(
      id: 'upgrade-instruction',
      name: 'Synthetic instruction',
      createdAt: day));
  await storage.setStartScreen(1);
  await box.put(markerKey, ['seeded']);
  // Exercise the schema 4 → 5 migration using a deliberately versioned fixture.
  await box.put('__meta_schema_version__', [4]);
  await box.flush();
}

Future<void> verify(HiveService storage, Box<List> box,
    {required bool migrated}) async {
  require(box.get(markerKey)?.single == 'seeded', 'Hive fixture marker');
  final tasks = storage.getTasksForDate(day).where((task) => task.id == taskId);
  final task = tasks.single;
  require(
      task.task == 'Synthetic upgrade task' &&
          task.description == 'Edit while sync is disabled' &&
          task.steps?.single.id == 'upgrade-step',
      'Task and subtask contents');
  require(storage.magicInputDraft('upgrade')?.input == 'Synthetic Magic Todo',
      'Magic Todo contents');
  require(
      storage.getJournalEntryForDate(day)?.reflection ==
          'Synthetic journal reflection',
      'Journal contents');
  require(storage.getProductivitySnapshots().any((item) => item.date == day),
      'Productivity history');
  require(storage.getInstructions().single.name == 'Synthetic instruction',
      'Instruction contents');
  require(storage.getStartScreen() == 1, 'Settings');
  final profile = storage.getUserProfile();
  final reward = storage.getRewardGoals().single;
  require(
      profile.fullName == 'Synthetic User' &&
          reward.id == 'upgrade-reward' &&
          reward.targetAmountRupees == 250,
      'Profile and reward contents');
  final photo = File(profile.profilePhotoPath);
  require(
      reward.imagePath == photo.path &&
          (await photo.readAsBytes()).join(',') == fixtureBytes.join(','),
      'Image contents');
  final pending = box.get('__cloud_pending__$taskId');
  require(
      pending?.first == false &&
          (pending![1] as Task).description == task.description,
      'Offline outbox');
  if (migrated) {
    require(
        photo.parent.path.split(Platform.pathSeparator).last == 'attachments',
        'Durable image directory');
    require(
        box.get('__meta_schema_version__')?.single == 5, 'Schema migration');
    require(await File('${box.path}.before-schema-4.backup').exists(),
        'Schema backup');
    require(await File('${box.path}.before-attachments-v1.backup').exists(),
        'Attachment backup');
  }
}

void require(bool passed, String check) {
  if (!passed) throw StateError('Synthetic upgrade check failed: $check');
}
