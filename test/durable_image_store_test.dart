import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:momentum/models/instruction.dart';
import 'package:momentum/models/journey_entry.dart';
import 'package:momentum/models/reward_money.dart';
import 'package:momentum/models/user_profile.dart';
import 'package:momentum/services/hive_service.dart';

import '../tool/ci/android_upgrade_fixture.dart' as upgrade;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final service = HiveService.instance;
  late Directory directory;
  late Directory cache;
  final date = DateTime(2026, 1, 2);
  const imageBytes = [19, 5, 107, 42];

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('momentum-images-');
    cache = await directory.createTemp('cache-');
    Hive.init(directory.path);
    await service.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('picked images survive eviction and keep one copy of identical bytes',
      () async {
    final first = File('${cache.path}/first.jpg');
    final second = File('${cache.path}/second.jpg');
    await first.writeAsBytes(imageBytes);
    await second.writeAsBytes(imageBytes);
    final path = await service.persistPickedImage(first.path);
    expect(await service.persistPickedImage(second.path), path);
    await service.saveUserProfile(
        UserProfile.defaults().copyWith(profilePhotoPath: path));
    await cache.delete(recursive: true);

    await Hive.close();
    await service.init();
    expect(service.getUserProfile().profilePhotoPath, path);
    expect(await File(path).readAsBytes(), imageBytes);
    expect(await File(path).parent.list().length, 1);
  });

  test('the Android upgrade fixture survives a schema 4 to 5 Hive restart',
      () async {
    final before = Hive.box<List>(service.boxName);
    await upgrade.seed(service, before, cache);
    await upgrade.verify(service, before, migrated: false);

    await Hive.close();
    await service.init();
    final after = Hive.box<List>(service.boxName);
    await upgrade.verify(service, after, migrated: true);
  });

  test('instruction photos persist on save and migrate only legacy path slots',
      () async {
    final photo =
        await File('${cache.path}/instruction.jpg').writeAsBytes(imageBytes);
    final missing = '${cache.path}/missing-instruction.jpg';
    InstructionRule rule(String id) => InstructionRule(
          id: id,
          name: id,
          createdAt: date,
          imagePaths: [photo.path, missing],
          coverImagePath: photo.path,
          options: [
            InstructionOption(
              id: 'option',
              name: 'Photo option',
              bonusPoints: 5,
              pointsEarned: 1,
              imagePaths: [photo.path, missing],
              coverImagePath: photo.path,
            ),
          ],
        );

    await service.saveInstruction(rule('saved'));
    final saved = service.getInstructions().single;
    final path = saved.coverImagePath;
    expect(File(path).parent.path.split(Platform.pathSeparator).last,
        'attachments');
    expect(saved.imagePaths, [path, missing]);
    expect(saved.options.single.coverImagePath, path);
    expect(saved.options.single.imagePaths, [path, missing]);

    const legacyKey = '__instruction__legacy';
    final legacy = rule('legacy').toStorageList()..add('legacy rule field');
    final rawOption = List<dynamic>.of((legacy[16] as List).single as List)
      ..add('legacy option field');
    legacy[16] = [
      rawOption,
      {'legacy option row': true}
    ];
    final box = Hive.box<List>(service.boxName);
    await box.put(legacyKey, legacy);
    await Hive.close();

    await service.init();
    final expected = List<dynamic>.of(legacy)
      ..[16] = [
        List<dynamic>.of(rawOption)
          ..[6] = [path, missing]
          ..[7] = path,
        {'legacy option row': true},
      ]
      ..[18] = [path, missing]
      ..[19] = path;
    expect(Hive.box<List>(service.boxName).get(legacyKey), expected);
    await cache.delete(recursive: true);
    expect(await File(path).readAsBytes(), imageBytes);
  });

  test('startup migrates legacy profile, reward, gallery and journey photos',
      () async {
    final photo = File('${cache.path}/legacy.jpg');
    await photo.writeAsBytes(imageBytes);
    final missing = '${cache.path}/already-missing.jpg';
    final box = Hive.box<List>(service.boxName);
    final boxPath = box.path!;
    final legacyProfile = UserProfile.defaults(fullName: 'Photo fixture')
        .copyWith(
            profilePhotoPath: photo.path, photoHistory: [photo.path, missing]);
    final legacyProfileFields = legacyProfile.toStorageList()..[0] = '';
    await box.put('__meta_username__', ['Photo fixture']);
    await box.put('__meta_user_profile__', legacyProfileFields);
    await service.saveRewardGoal(RewardGoal(
      id: 'legacy-image',
      name: 'Photo goal',
      targetAmountRupees: 200,
      imagePath: photo.path,
      images: [
        RewardGoalImage(
            path: photo.path, caption: 'Camera photo', dateAdded: date),
        RewardGoalImage(
            path: missing, caption: 'Missing photo', dateAdded: date),
      ],
      milestones: [
        RewardGoalMilestone(
            id: 'photo', percent: 50, title: 'Halfway', imagePath: photo.path),
      ],
      createdAt: date,
    ));
    const rewardKey = '__reward_goal__legacy-image';
    final legacyGoalFields = List<dynamic>.of(box.get(rewardKey)!)
      ..add({'legacy reward field': true});
    final legacyGallery = List<dynamic>.of(legacyGoalFields[12] as List);
    legacyGallery[0] = List<dynamic>.of(legacyGallery[0] as List)
      ..add('legacy gallery field');
    legacyGallery.add({'legacy gallery row': true});
    legacyGoalFields[12] = legacyGallery;
    final legacyMilestones = List<dynamic>.of(legacyGoalFields[13] as List);
    legacyMilestones[0] = List<dynamic>.of(legacyMilestones[0] as List)
      ..add('legacy milestone field');
    legacyGoalFields[13] = legacyMilestones;
    await box.put(rewardKey, legacyGoalFields);
    await service.saveJourneyEntry(JourneyEntry(
      id: 'profile_fixture',
      date: date,
      type: 'Profile update',
      title: 'Profile update',
      description: 'Synthetic history',
      colorValue: 0xFF000000,
      imageUrl: photo.path,
    ));
    await box.flush();
    final originalBoxBytes = await File(boxPath).readAsBytes();
    await Hive.close();

    await service.init();
    final path = service.getUserProfile().profilePhotoPath;
    final backup = File('$boxPath.before-attachments-v1.backup');
    expect(await backup.readAsBytes(), originalBoxBytes);
    expect(service.getUserProfile().displayName, 'Photo fixture');
    expect(service.getUserProfile().photoHistory, [path, missing]);
    expect(await photo.exists(), isTrue);
    expect(await File(path).readAsBytes(), imageBytes);
    final goal = service.getRewardGoals().single;
    expect(goal.imagePath, path);
    expect(goal.galleryImages.map((image) => image.path), [path, missing]);
    expect(goal.galleryImages.first.caption, 'Camera photo');
    expect(goal.milestones.single.imagePath, path);
    expect(goal.history.map((entry) => entry.title), ['Goal created']);
    expect(Hive.box<List>(service.boxName).get(rewardKey), [
      ...legacyGoalFields.take(4),
      path,
      ...legacyGoalFields.skip(5).take(7),
      [
        [path, ...(legacyGallery[0] as List).skip(1)],
        ...legacyGallery.skip(1),
      ],
      [
        [
          ...(legacyMilestones[0] as List).take(4),
          path,
          ...(legacyMilestones[0] as List).skip(5),
        ],
      ],
      ...legacyGoalFields.skip(14),
    ]);
    expect(
        service
            .getAllJourneyEntries()
            .singleWhere((entry) => entry.id == 'profile_fixture')
            .imageUrl,
        path);

    await cache.delete(recursive: true);
    await Hive.close();
    await service.init();
    expect(await File(path).readAsBytes(), imageBytes);
    expect(service.getRewardGoals().single.coverImagePath, path);
    expect(await backup.readAsBytes(), originalBoxBytes);
    expect(await File(path).parent.list().length, 1);
  });

  test('a relocated Hive snapshot recovers verified attachments on restart',
      () async {
    final picked =
        await File('${cache.path}/picked.jpg').writeAsBytes(imageBytes);
    final second = await File('${cache.path}/other.jpg').writeAsBytes([98, 73]);
    final originalPath = await service.persistPickedImage(picked.path);
    final otherPath = await service.persistPickedImage(second.path);
    final originalDigest = File(originalPath).uri.pathSegments.last;
    final otherDigest = File(otherPath).uri.pathSegments.last;
    final foreignPath = Platform.isWindows
        ? '/previous/files/attachments/$otherDigest'
        : r'X:\previous\files\attachments\' + otherDigest;
    for (final path in [originalPath, otherPath, originalPath]) {
      await service.saveUserProfile(
          service.getUserProfile().copyWith(profilePhotoPath: path));
    }
    const profileKey = '__meta_user_profile__';
    const legacyHistoryValue = {'legacy field': 3};
    final box = Hive.box<List>(service.boxName);
    final profile = List<dynamic>.of(box.get(profileKey)!);
    profile[8] = [...profile[8] as List, '', legacyHistoryValue];
    await box.put(profileKey, profile);
    await service.saveJourneyEntry(JourneyEntry(
      id: 'journal-photo',
      date: date,
      type: 'Journal note',
      title: 'Synthetic journey journal',
      description: 'Photo recovered with its journey entry',
      colorValue: 0xFF000000,
      imageUrl: foreignPath,
    ));
    await service.saveInstruction(InstructionRule(
      id: 'restore',
      name: 'Restore instruction',
      createdAt: date,
      imagePaths: [originalPath],
      coverImagePath: originalPath,
      options: [
        InstructionOption(
          id: 'option',
          name: 'Photo option',
          bonusPoints: 5,
          pointsEarned: 1,
          imagePaths: [originalPath],
          coverImagePath: originalPath,
        ),
      ],
    ));
    await service.saveRewardGoal(RewardGoal(
      id: 'restore',
      name: 'Restore reward',
      targetAmountRupees: 200,
      imagePath: originalPath,
      images: [RewardGoalImage(path: originalPath, dateAdded: date)],
      milestones: [
        RewardGoalMilestone(
          id: 'photo',
          percent: 50,
          title: 'Halfway',
          imagePath: originalPath,
        ),
      ],
      createdAt: date,
    ));
    final source = File(Hive.box<List>(service.boxName).path!);
    await Hive.close();
    final snapshot = await source.readAsBytes();
    final restored = await Directory('${directory.path}/restored').create();
    final restoredAttachments =
        await Directory('${restored.path}/attachments').create();
    await source.copy('${restored.path}/${source.uri.pathSegments.last}');
    final restoredImage = await File(originalPath)
        .copy('${restoredAttachments.path}/$originalDigest');
    final restoredOther = File('${restoredAttachments.path}/$otherDigest');
    await restoredOther.writeAsBytes([3, 9]);
    final retained = await Directory('${directory.path}/retained').create();
    await File(originalPath).rename('${retained.path}/$originalDigest');

    Hive.init(restored.path);
    await service.init();
    String? journeyPhoto() => service
        .getAllJourneyEntries()
        .singleWhere((entry) => entry.id == 'journal-photo')
        .imageUrl;
    expect(
        File(service.getUserProfile().profilePhotoPath).uri, restoredImage.uri);
    expect(service.getUserProfile().photoHistory, contains(otherPath));
    expect(journeyPhoto(), foreignPath);
    expect(await restoredOther.readAsBytes(), [3, 9]);
    expect(service.unavailableAttachmentCount, 1);
    final instruction = service.getInstructions().single;
    expect(File(instruction.coverImagePath).uri, restoredImage.uri);
    expect(File(instruction.imagePaths.single).uri, restoredImage.uri);
    expect(
        File(instruction.options.single.coverImagePath).uri, restoredImage.uri);
    expect(File(instruction.options.single.imagePaths.single).uri,
        restoredImage.uri);
    final reward = service.getRewardGoals().single;
    expect(File(reward.imagePath).uri, restoredImage.uri);
    expect(File(reward.galleryImages.single.path).uri, restoredImage.uri);
    expect(File(reward.milestones.single.imagePath).uri, restoredImage.uri);

    await Hive.close();
    // Preserve the damaged copy as well as the verified original.
    await restoredOther.rename('${restored.path}/damaged-image');
    await File(otherPath).copy(restoredOther.path);
    await service.init();
    expect(File(journeyPhoto()!).uri, restoredOther.uri);
    expect(service.unavailableAttachmentCount, 0);
    expect(
        service
            .getUserProfile()
            .photoHistory
            .take(2)
            .map((path) => File(path).uri),
        [restoredOther.uri, restoredImage.uri]);
    expect(await restoredImage.readAsBytes(), imageBytes);
    expect(await restoredOther.readAsBytes(), [98, 73]);
    expect(await source.readAsBytes(), snapshot);
    expect(await File('${retained.path}/$originalDigest').readAsBytes(),
        imageBytes);
    expect(await File(otherPath).readAsBytes(), [98, 73]);
    expect(await File('${restored.path}/damaged-image').readAsBytes(), [3, 9]);
    expect(Hive.box<List>(service.boxName).get(profileKey)![8],
        containsAll(['', legacyHistoryValue]));

    await Hive.close();
    await service.init();
    expect(File(journeyPhoto()!).uri, restoredOther.uri);
    expect(await restoredAttachments.list().length, 2);
  });
}
