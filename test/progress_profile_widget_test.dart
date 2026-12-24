import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:momentum/models/user_profile.dart';
import 'package:momentum/screens/productivity_timeline_view.dart';
import 'package:momentum/services/hive_service.dart';
import 'package:momentum/widgets/profile_avatar.dart';

import 'support/hive_widget_interaction.dart';

void main() {
  late Directory directory;
  late File photo;
  late _ProfileStorage storage;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('progress_profile_qa_');
    photo = await File('app_icon.png').copy('${directory.path}/profile.png');
    Hive.init(directory.path);
    storage = _ProfileStorage();
    await storage.init();
    await storage.saveUserProfile(
      UserProfile.defaults(fullName: 'Morgan Reed').copyWith(
        nickname: 'morgan',
        bio: 'Finish what matters',
        avatarBorderStyle: 'Golden Frame',
        profilePhotoPath: photo.path,
      ),
    );
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('removing a profile photo retains the gallery and initials',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
        MaterialApp(home: ProductivityTimelineView(hiveService: storage)));
    await tester.pumpAndSettle();
    final profile = find.text('Profile, photos and reward budget');
    await tester.scrollUntilVisible(profile, 400,
        scrollable: find.byType(Scrollable).first);
    await tapVisible(tester, profile);
    final avatar = find.byType(ProfileAvatar);

    Future<void> openPhotoActions() async {
      await Scrollable.ensureVisible(tester.element(avatar), alignment: 0.4);
      await tester.pump();
      await tester.runAsync(() => tester.tap(avatar.hitTestable()));
      await tester.pumpAndSettle();
      expect(find.text('Change Profile Photo'), findsOneWidget);
    }

    expect(find.text('@morgan'), findsOneWidget);
    expect(find.textContaining('Finish what matters'), findsOneWidget);
    await openPhotoActions();
    final viewer = find.byType(Dialog);
    await tapAndWaitForHive(
        tester, find.text('View Current Photo'), () => tester.any(viewer),
        expected: 'The photo preview opens from the avatar menu');
    expect(find.descendant(of: viewer, matching: find.text('Golden Frame')),
        findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(viewer, findsNothing);

    await openPhotoActions();
    await tapAndWaitForHive(
        tester, find.text('Remove Photo'), () => storage.profileWrites == 2,
        expected: 'Removing the photo commits the profile and photo history');
    expect(storage.getUserProfile().profilePhotoPath, isEmpty);
    expect(storage.getUserProfile().photoHistory, [photo.path]);
    expect(storage.getUserProfile().displayName, 'Morgan Reed');
    expect(
        find.descendant(of: avatar, matching: find.text('MR')), findsOneWidget);
    expect(await tester.runAsync(photo.exists), isTrue);

    final gallery = find.text('Profile Photo Gallery');
    await tester.scrollUntilVisible(gallery, 400,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Add a profile photo to start your progress gallery.'),
        findsNothing);
    final photoList = find.byWidgetPredicate((widget) =>
        widget is ListView && widget.scrollDirection == Axis.horizontal);
    final galleryPhoto =
        find.descendant(of: photoList, matching: find.byType(Image));
    expect(galleryPhoto, findsOneWidget);
    final decodedPhoto = find.descendant(
      of: galleryPhoto,
      matching: find.byWidgetPredicate(
        (widget) => widget is RawImage && widget.image != null,
      ),
    );
    // A mounted Image can still be reading the fixture on a worker thread.
    await waitForHive(tester, () => tester.any(decodedPhoto),
        expected: 'The retained gallery photo renders before fixture cleanup');
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}

class _ProfileStorage extends HiveService {
  _ProfileStorage()
      : super.forTesting(
            boxName: 'progress_profile_qa', apiBaseUrl: '', webSocketUrl: '');

  var profileWrites = 0;

  @override
  Future<void> saveUserProfile(UserProfile profile) async {
    await super.saveUserProfile(profile);
    profileWrites++;
  }
}
