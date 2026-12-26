import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:image_picker/image_picker.dart';

import '../models/productivity_snapshot.dart';
import '../models/task_model.dart';
import '../models/reward_money.dart';
import '../models/rank_profile.dart';
import '../models/user_profile.dart';
import '../services/hive_service.dart';
import '../services/image_attachment_picker.dart';
import '../services/recovery_diagnostics.dart';
import '../widgets/profile_avatar.dart';
import '../utils/text_formatters.dart';
import '../utils/entity_id.dart';
import '../widgets/app_text.dart';

class ProductivityTimelineView extends StatefulWidget {
  final HiveService hiveService;

  const ProductivityTimelineView({super.key, required this.hiveService});

  @override
  State<ProductivityTimelineView> createState() =>
      _ProductivityTimelineViewState();
}

class _ProductivityTimelineViewState extends State<ProductivityTimelineView> {
  String _range = 'Last 30 Days';
  String _followedPiePeriod = _TimelineFollowedPeriod.daily;
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        elevation: 0,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        title: const Text('Progress'),
      ),
      body: ValueListenableBuilder(
        valueListenable: widget.hiveService.getBoxListenable(),
        builder: (context, box, child) {
          final snapshots = widget.hiveService.getProductivitySnapshots();
          final stats = widget.hiveService.getLifetimeProductivityStats();
          final username = widget.hiveService.getUsername();
          final userProfile = widget.hiveService.getUserProfile();
          final filtered = _filterSnapshots(snapshots, _range);
          return Align(
            alignment: AlignmentDirectional.topStart,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  _TrendCard(
                    snapshots: filtered,
                    selectedRange: _range,
                    onRangeChanged: (value) => setState(() => _range = value),
                    onTapSnapshot: _showSnapshotDetails,
                  ),
                  SizedBox(height: 16),
                  _PointsTotalsCard(snapshots: snapshots, stats: stats),
                  SizedBox(height: 16),
                  _PointsAnalyticsCard(snapshots: snapshots),
                  SizedBox(height: 16),
                  _TimelineFollowedPieCard(
                    period: _followedPiePeriod,
                    counts: _followedCountsForPeriod(_followedPiePeriod),
                    onPeriodChanged: (period) =>
                        setState(() => _followedPiePeriod = period),
                  ),
                  SizedBox(height: 16),
                  _OverviewCards(stats: stats),
                  SizedBox(height: 16),
                  _HistoryList(
                      snapshots: snapshots.reversed.toList(),
                      onTapSnapshot: _showSnapshotDetails),
                  SizedBox(height: 16),
                  _HeatMapCard(
                    snapshots: snapshots,
                    onTapSnapshot: _showSnapshotDetails,
                  ),
                  SizedBox(height: 16),
                  _ReportsCard(snapshots: snapshots),
                  ExpansionTile(
                      title: Text('Profile, photos and reward budget'),
                      children: [
                        _LifetimePerformanceCard(
                            username: username,
                            stats: stats,
                            userProfile: userProfile,
                            hiveService: widget.hiveService),
                        SizedBox(height: 16),
                        _RewardMoneyCard(hiveService: widget.hiveService),
                        SizedBox(height: 16),
                        _PhotoGalleryCard(userProfile: userProfile),
                        SizedBox(height: 16),
                      ]),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  List<ProductivitySnapshot> _filterSnapshots(
      List<ProductivitySnapshot> snapshots, String range) {
    if (range == 'All Time') return snapshots;
    final now = DateTime.now();
    final days = switch (range) {
      'Last 7 Days' => 7,
      'Last 90 Days' => 90,
      'Last Year' => 365,
      _ => 30,
    };
    final cutoff = DateTime(now.year, now.month, now.day)
        .subtract(Duration(days: days - 1));
    return snapshots
        .where((snapshot) => !snapshot.date.isBefore(cutoff))
        .toList();
  }

  _TimelineFollowedCounts _followedCountsForPeriod(String period) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = _periodStart(today, period);
    var routineTasks = 0;
    var nonRoutineTasks = 0;

    for (final entry in widget.hiveService.getAllTasksByDate().entries) {
      final day = DateTime(entry.key.year, entry.key.month, entry.key.day);
      if (day.isBefore(start) || day.isAfter(today)) continue;
      for (final task in entry.value) {
        if (!_taskIsCompleted(task)) continue;
        if (task.repeatTask) {
          routineTasks++;
        } else {
          nonRoutineTasks++;
        }
      }
    }

    var followedInstructions = 0;
    for (final instruction in widget.hiveService.getInstructions()) {
      for (final history in instruction.history) {
        final day =
            DateTime(history.date.year, history.date.month, history.date.day);
        if (day.isBefore(start) || day.isAfter(today)) continue;
        if (history.followed) followedInstructions++;
      }
    }

    return _TimelineFollowedCounts(
      routineTasks: routineTasks,
      nonRoutineTasks: nonRoutineTasks,
      instructions: followedInstructions,
    );
  }

  DateTime _periodStart(DateTime today, String period) {
    return switch (period) {
      _TimelineFollowedPeriod.weekly =>
        today.subtract(Duration(days: today.weekday - 1)),
      _TimelineFollowedPeriod.monthly => DateTime(today.year, today.month),
      _TimelineFollowedPeriod.yearly => DateTime(today.year),
      _ => today,
    };
  }

  bool _taskIsCompleted(Task task) =>
      task.done || task.status.trim().toLowerCase() == 'completed';

  void _showSnapshotDetails(ProductivitySnapshot snapshot) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_formatDate(snapshot.date)),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _detailLine('Total Hours', _formatHours(snapshot.totalHours)),
              _detailLine('Both', _formatHours(snapshot.bothHours)),
              _detailLine('Important', _formatHours(snapshot.importantHours)),
              _detailLine('Urgent', _formatHours(snapshot.urgentHours)),
              _detailLine('Neither', _formatHours(snapshot.neitherHours)),
              _detailLine('Base Points', '+${snapshot.basePoints}'),
              _detailLine('Streak Bonus', '+${snapshot.streakBonusPoints}'),
              _detailLine('Total Points',
                  '${snapshot.totalPoints} / ${ProductivitySnapshot.maximumPoints.round()}'),
              _detailLine('Productivity',
                  '${snapshot.productivityScore.toStringAsFixed(1)}%'),
              _detailLine('Rating', snapshot.rating),
              SizedBox(height: 12),
              Text('Points history',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              SizedBox(height: 6),
              if (snapshot.pointEvents.isEmpty)
                Text('No point events recorded for this day.')
              else
                ...snapshot.pointEvents.map((event) => Padding(
                      padding: EdgeInsets.only(bottom: 6),
                      child: Text(
                          '• ${event.title}: base +${event.basePoints}, bonus +${event.streakBonusPoints}, total +${event.totalPoints}${event.reason.isEmpty ? '' : ' (${event.reason})'}'),
                    )),
              SizedBox(height: 12),
              Text('Completed work',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              SizedBox(height: 6),
              if (snapshot.completedTaskNames.isEmpty)
                Text('No completed tasks recorded for this day.')
              else
                ...snapshot.completedTaskNames.map((task) => Padding(
                      padding: EdgeInsets.only(bottom: 4),
                      child: Text('• $task'),
                    )),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: Text('Close'))
        ],
      ),
    );
  }

  Widget _detailLine(String label, String value) {
    return Padding(
      padding: EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(
              child:
                  Text(label, style: TextStyle(fontWeight: FontWeight.w700))),
          Text(value),
        ],
      ),
    );
  }
}

class _LifetimePerformanceCard extends StatelessWidget {
  final String username;
  final LifetimeProductivityStats stats;
  final UserProfile userProfile;
  final HiveService hiveService;

  const _LifetimePerformanceCard(
      {required this.username,
      required this.stats,
      required this.userProfile,
      required this.hiveService});

  @override
  Widget build(BuildContext context) {
    final rank = RankTier.forLevel(stats.level);
    final currentAchievement = _achievementForPoints(stats.totalPoints);
    final nextAchievement = _nextAchievementForPoints(stats.totalPoints);
    final milestone = nextAchievement?.points ?? currentAchievement.points;
    final progress = milestone == 0
        ? 1.0
        : (stats.totalPoints / milestone).clamp(0.0, 1.0).toDouble();
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    ProductivitySnapshot? todaySnapshot;
    for (final snapshot in stats.snapshots) {
      final snapshotDate =
          DateTime(snapshot.date.year, snapshot.date.month, snapshot.date.day);
      if (snapshotDate == todayDate) {
        todaySnapshot = snapshot;
        break;
      }
    }

    return _TimelineSection(
      title: '👤 Lifetime Performance',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ProfileAvatar(
                profile: userProfile,
                radius: 38,
                accentColor: Color(rank.colorValue),
                badge: rank.emoji,
                onTap: () => _showProfilePhotoActions(context),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(username,
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.onSurface)),
                    if (userProfile.nickname.isNotEmpty)
                      Text('@${userProfile.nickname}',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant)),
                    SizedBox(height: 2),
                    Text('🏆 Rank: ${rank.name}  •  ⭐ Level: ${stats.level}',
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant)),
                    if (userProfile.bio.isNotEmpty)
                      Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text('“${userProfile.bio}”',
                            style: TextStyle(
                                fontStyle: FontStyle.italic,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant)),
                      ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => _showEditProfileDialog(context),
            icon: Icon(Icons.edit),
            label: Text('Edit Profile'),
            style: OutlinedButton.styleFrom(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999))),
          ),
          SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _StatTile(
                  label: '💎 Lifetime Points',
                  value: _formatInt(stats.totalPoints)),
              _StatTile(
                  label: '⭐ Today’s Points',
                  value: '+${_formatInt(todaySnapshot?.totalPoints ?? 0)}'),
              _StatTile(
                  label: '🔥 Today’s Bonus',
                  value:
                      '+${_formatInt(todaySnapshot?.streakBonusPoints ?? 0)}'),
              _StatTile(label: 'Experience (XP)', value: _formatInt(stats.xp)),
              _StatTile(
                  label: '🔥 Current Streak',
                  value: '${stats.currentStreak} days'),
              _StatTile(
                  label: '🏅 Best Streak', value: '${stats.bestStreak} days'),
              _StatTile(
                  label: '📊 Avg Productivity',
                  value: '${stats.averageDailyScore.toStringAsFixed(1)}%'),
              _StatTile(
                  label: '⏱ Focus Hours',
                  value: _formatHours(stats.totalFocusHours)),
              _StatTile(
                  label: '✅ Tasks Completed',
                  value: _formatInt(stats.totalCompletedTasks)),
              _StatTile(
                  label: '📚 Phases Completed',
                  value: _formatInt(stats.projectPhasesCompleted)),
              _StatTile(
                  label: '🎁 Total Bonus Earned',
                  value: '+${_formatInt(stats.totalBonusEarned)}'),
              _StatTile(
                  label: '🏆 Highest Streak Bonus',
                  value: '+${_formatInt(stats.highestStreakBonus)}'),
              _StatTile(
                  label: '📅 Active Days', value: _formatInt(stats.activeDays)),
              _StatTile(
                  label: '🏅 Achievement',
                  value:
                      '${currentAchievement.emoji} ${currentAchievement.name}'),
            ].map((tile) => SizedBox(width: 168, child: tile)).toList(),
          ),
          SizedBox(height: 16),
          Text('Lifetime Points Milestone',
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurface)),
          SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 12,
              color: Theme.of(context).colorScheme.primary,
              backgroundColor: Colors.black12,
            ),
          ),
          SizedBox(height: 6),
          Text(
            nextAchievement == null
                ? '${_formatInt(stats.totalPoints)} lifetime points • All milestones unlocked'
                : '${_formatInt(stats.totalPoints)} / ${_formatInt(nextAchievement.points)} (${(progress * 100).round()}%) • Next: ${nextAchievement.emoji} ${nextAchievement.name}',
            style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700),
          ),
          SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _pointAchievements.map((achievement) {
              final unlocked = stats.totalPoints >= achievement.points;
              return Chip(
                avatar: Text(achievement.emoji),
                label: Text(
                    '${achievement.name} (${_formatInt(achievement.points)})'),
                backgroundColor: unlocked
                    ? Theme.of(context).colorScheme.primary.withAlpha(36)
                    : Colors.grey.shade200,
                labelStyle: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: unlocked
                        ? Theme.of(context).colorScheme.onSurface
                        : Colors.black45),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Future<void> _showProfilePhotoActions(BuildContext context) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 8, 20, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Change Profile Photo',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              ),
            ),
            ListTile(
                leading: Icon(Icons.photo_camera_outlined),
                title: Text('Take Photo'),
                onTap: () => Navigator.pop(context, 'camera')),
            ListTile(
                leading: Icon(Icons.photo_library_outlined),
                title: Text('Choose from Gallery'),
                onTap: () => Navigator.pop(context, 'gallery')),
            ListTile(
                leading: Icon(Icons.visibility_outlined),
                title: Text('View Current Photo'),
                onTap: () => Navigator.pop(context, 'view')),
            ListTile(
                leading: Icon(Icons.crop_outlined),
                title: Text('Crop & Edit'),
                onTap: () => Navigator.pop(context, 'edit')),
            ListTile(
                leading: Icon(Icons.delete_outline),
                title: Text('Remove Photo'),
                onTap: () => Navigator.pop(context, 'remove')),
            ListTile(
                leading: Icon(Icons.close),
                title: Text('Cancel'),
                onTap: () => Navigator.pop(context, 'cancel')),
          ],
        ),
      ),
    );
    if (action == null || action == 'cancel') return;
    if (action == 'view') {
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => Dialog(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ProfileAvatar(
                    profile: userProfile,
                    radius: 120,
                    accentColor:
                        Color(RankTier.forLevel(stats.level).colorValue),
                    badge: RankTier.forLevel(stats.level).emoji),
                SizedBox(height: 16),
                Text(userProfile.displayName,
                    style:
                        TextStyle(fontWeight: FontWeight.w600, fontSize: 20)),
                Text(userProfile.avatarBorderStyle),
              ],
            ),
          ),
        ),
      );
      return;
    }
    if (action == 'remove') {
      await hiveService.removeProfilePhoto();
      return;
    }

    if (!context.mounted) return;
    final source =
        action == 'camera' ? ImageSource.camera : ImageSource.gallery;
    await _pickAndSaveProfilePhoto(context, source);
  }

  Future<void> _pickAndSaveProfilePhoto(
      BuildContext context, ImageSource source) async {
    try {
      final path = await pickDurableImage(source,
          persist: hiveService.persistPickedImage, maxSize: 1200);
      if (path == null || !context.mounted) return;
      await hiveService.saveUserProfile(
          hiveService.getUserProfile().copyWith(profilePhotoPath: path));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Profile photo updated')),
      );
    } catch (error, stackTrace) {
      recordRecoveryFailure('profile.attachment.save', error, stackTrace);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(imageAttachmentFailureMessage(error, source))),
      );
    }
  }

  Future<void> _showEditProfileDialog(BuildContext context) async {
    final nameController = TextEditingController(text: userProfile.fullName);
    final nicknameController =
        TextEditingController(text: userProfile.nickname);
    final bioController = TextEditingController(text: userProfile.bio);
    final occupationController =
        TextEditingController(text: userProfile.occupation);
    final birthdayController =
        TextEditingController(text: userProfile.birthday);
    const themeOptions = ['Light', 'Dark', 'Gamified', 'Calm', 'Minimal'];
    const frameOptions = [
      'Silver',
      'Blue Glow',
      'Green Ring',
      'Purple Aura',
      'Golden Frame',
      'Animated Rainbow'
    ];
    var selectedTheme = themeOptions.contains(userProfile.favoriteTheme)
        ? userProfile.favoriteTheme
        : 'Calm';
    var selectedFrame = frameOptions.contains(userProfile.avatarBorderStyle)
        ? userProfile.avatarBorderStyle
        : 'Silver';
    final saved = await showDialog<UserProfile>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Edit Profile'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                    controller: nameController,
                    decoration: InputDecoration(labelText: 'Full Name')),
                TextField(
                    controller: nicknameController,
                    decoration: InputDecoration(labelText: 'Nickname')),
                TextField(
                    controller: bioController,
                    decoration:
                        InputDecoration(labelText: 'Bio / Personal Quote')),
                TextField(
                    controller: occupationController,
                    decoration: InputDecoration(labelText: 'Occupation')),
                TextField(
                    controller: birthdayController,
                    decoration:
                        InputDecoration(labelText: 'Birthday (Optional)')),
                DropdownButtonFormField<String>(
                  initialValue: selectedTheme,
                  decoration: InputDecoration(labelText: 'Favorite Theme'),
                  items: themeOptions
                      .map((theme) =>
                          DropdownMenuItem(value: theme, child: Text(theme)))
                      .toList(),
                  onChanged: (value) => setDialogState(
                      () => selectedTheme = value ?? selectedTheme),
                ),
                DropdownButtonFormField<String>(
                  initialValue: selectedFrame,
                  decoration: InputDecoration(labelText: 'Avatar Border Style'),
                  items: frameOptions
                      .map((frame) =>
                          DropdownMenuItem(value: frame, child: Text(frame)))
                      .toList(),
                  onChanged: (value) => setDialogState(
                      () => selectedFrame = value ?? selectedFrame),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context), child: Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(
                context,
                userProfile.copyWith(
                  fullName: nameController.text,
                  nickname: nicknameController.text,
                  bio: bioController.text,
                  occupation: occupationController.text,
                  birthday: birthdayController.text,
                  favoriteTheme: selectedTheme,
                  avatarBorderStyle: selectedFrame,
                ),
              ),
              child: Text('Save'),
            ),
          ],
        ),
      ),
    );
    nameController.dispose();
    nicknameController.dispose();
    bioController.dispose();
    occupationController.dispose();
    birthdayController.dispose();
    if (saved != null) await hiveService.saveUserProfile(saved);
  }
}

class _PhotoGalleryCard extends StatelessWidget {
  final UserProfile userProfile;
  const _PhotoGalleryCard({required this.userProfile});

  @override
  Widget build(BuildContext context) {
    final photos = <String>[
      if (userProfile.profilePhotoPath.trim().isNotEmpty)
        userProfile.profilePhotoPath,
      ...userProfile.photoHistory,
    ].where((path) => path.trim().isNotEmpty).toList();
    return _TimelineSection(
      title: 'Profile Photo Gallery',
      child: photos.isEmpty
          ? Text('Add a profile photo to start your progress gallery.',
              style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurfaceVariant))
          : SizedBox(
              height: 86,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: photos.length,
                separatorBuilder: (_, __) => SizedBox(width: 10),
                itemBuilder: (context, index) => ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: kIsWeb
                      ? const SizedBox(
                          width: 86,
                          height: 86,
                          child: Icon(Icons.image_not_supported_outlined))
                      : Image.file(
                          File(photos[index]),
                          width: 86,
                          height: 86,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                              width: 86,
                              height: 86,
                              color: Theme.of(context).colorScheme.surface,
                              child: Icon(Icons.person,
                                  color:
                                      Theme.of(context).colorScheme.primary)),
                        ),
                ),
              ),
            ),
    );
  }
}

class _TimelineFollowedPeriod {
  static const String daily = 'Daily';
  static const String weekly = 'Weekly';
  static const String monthly = 'Monthly';
  static const String yearly = 'Yearly';
  static const List<String> values = [daily, weekly, monthly, yearly];
}

class _TimelineFollowedCounts {
  final int routineTasks;
  final int nonRoutineTasks;
  final int instructions;

  _TimelineFollowedCounts({
    required this.routineTasks,
    required this.nonRoutineTasks,
    required this.instructions,
  });

  int get total => routineTasks + nonRoutineTasks + instructions;
}

class _TimelineFollowedPieCard extends StatelessWidget {
  final String period;
  final _TimelineFollowedCounts counts;
  final ValueChanged<String> onPeriodChanged;

  const _TimelineFollowedPieCard({
    required this.period,
    required this.counts,
    required this.onPeriodChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final segments = [
      _TimelinePieSegment(
          label: 'Routine tasks',
          value: counts.routineTasks,
          color: scheme.primary),
      _TimelinePieSegment(
          label: 'Non-routine tasks',
          value: counts.nonRoutineTasks,
          color: Color.alphaBlend(
              scheme.onSurface.withValues(alpha: 0.60), scheme.surface)),
      _TimelinePieSegment(
          label: 'Instructions',
          value: counts.instructions,
          color: Color.alphaBlend(
              scheme.onSurface.withValues(alpha: 0.30), scheme.surface)),
    ];

    return _TimelineSection(
      title: 'Tasks and instructions followed',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _TimelineFollowedPeriod.values.map((value) {
              final selected = value == period;
              return ChoiceChip(
                selected: selected,
                label: Text(value),
                onSelected: (_) => onPeriodChanged(value),
              );
            }).toList(),
          ),
          SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 460;
              final pie = SizedBox(
                width: 170,
                height: 170,
                child: CustomPaint(
                  painter: _TimelineFollowedPiePainter(
                    segments: segments,
                    trackColor: scheme.outlineVariant,
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_formatInt(counts.total),
                            style: theme.textTheme.headlineSmall),
                        Text('Followed', style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                ),
              );
              final legend = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: segments
                    .map((segment) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _TimelinePieLegendTile(
                              segment: segment, total: counts.total),
                        ))
                    .toList(),
              );
              if (narrow) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [pie, SizedBox(height: 16), legend],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  pie,
                  const SizedBox(width: 24),
                  Expanded(child: legend)
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _TimelinePieSegment {
  final String label;
  final int value;
  final Color color;
  _TimelinePieSegment(
      {required this.label, required this.value, required this.color});
}

class _TimelinePieLegendTile extends StatelessWidget {
  final _TimelinePieSegment segment;
  final int total;

  const _TimelinePieLegendTile({required this.segment, required this.total});

  @override
  Widget build(BuildContext context) {
    final percent = total == 0 ? 0 : ((segment.value / total) * 100).round();
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
              width: 12,
              height: 12,
              decoration:
                  BoxDecoration(color: segment.color, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Expanded(child: Text(segment.label, style: text.bodyMedium)),
          const SizedBox(width: 8),
          Flexible(
            child: Text('${_formatInt(segment.value)} · $percent%',
                textAlign: TextAlign.end, style: text.bodySmall),
          ),
        ],
      ),
    );
  }
}

class _TimelineFollowedPiePainter extends CustomPainter {
  final List<_TimelinePieSegment> segments;
  final Color trackColor;

  _TimelineFollowedPiePainter(
      {required this.segments, required this.trackColor});

  @override
  void paint(Canvas canvas, Size size) {
    final total = segments.fold<int>(0, (sum, segment) => sum + segment.value);
    final rect = Offset.zero & size;
    final strokeWidth = size.shortestSide * 0.18;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.butt;

    if (total == 0) {
      paint.color = trackColor;
      canvas.drawArc(rect.deflate(strokeWidth / 2), -math.pi / 2, math.pi * 2,
          false, paint);
      return;
    }

    var start = -math.pi / 2;
    for (final segment in segments.where((segment) => segment.value > 0)) {
      final sweep = (segment.value / total) * math.pi * 2;
      paint.color = segment.color;
      canvas.drawArc(rect.deflate(strokeWidth / 2), start, sweep, false, paint);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _TimelineFollowedPiePainter oldDelegate) =>
      oldDelegate.segments != segments || oldDelegate.trackColor != trackColor;
}

class _PointsTotalsCard extends StatelessWidget {
  final List<ProductivitySnapshot> snapshots;
  final LifetimeProductivityStats stats;

  const _PointsTotalsCard({required this.snapshots, required this.stats});

  @override
  Widget build(BuildContext context) {
    final basePoints =
        snapshots.fold<int>(0, (sum, snapshot) => sum + snapshot.basePoints);
    final streakBonus = snapshots.fold<int>(
        0, (sum, snapshot) => sum + snapshot.streakBonusPoints);
    final timingBonus = snapshots.fold<int>(
        0, (sum, snapshot) => sum + snapshot.timingBonusPoints);
    return _TimelineSection(
      title: 'Points totals',
      child: _StatsGrid(
        tiles: [
          _StatTile(
              label: 'Total points', value: _formatInt(stats.totalPoints)),
          _StatTile(label: 'Base points', value: _formatInt(basePoints)),
          _StatTile(
              label: 'Streak bonus', value: '+${_formatInt(streakBonus)}'),
          _StatTile(
              label: 'Timing bonus', value: '+${_formatInt(timingBonus)}'),
        ],
      ),
    );
  }
}

class _PointsAnalyticsCard extends StatelessWidget {
  final List<ProductivitySnapshot> snapshots;

  const _PointsAnalyticsCard({required this.snapshots});

  @override
  Widget build(BuildContext context) {
    final totalPoints =
        snapshots.fold<int>(0, (sum, snapshot) => sum + snapshot.totalPoints);
    final averagePoints =
        snapshots.isEmpty ? 0 : (totalPoints / snapshots.length).round();
    final best = snapshots.isEmpty
        ? null
        : snapshots.reduce((a, b) => a.totalPoints >= b.totalPoints ? a : b);
    return _TimelineSection(
      title: 'Points analytics',
      child: _StatsGrid(
        tiles: [
          _StatTile(label: 'Tracked days', value: _formatInt(snapshots.length)),
          _StatTile(label: 'Average per day', value: _formatInt(averagePoints)),
          _StatTile(
              label: 'Best day',
              value:
                  best == null ? '0' : '${_formatInt(best.totalPoints)} pts'),
          _StatTile(
              label: 'Last 7 days',
              value: _formatInt(_pointsSince(
                  snapshots, DateTime.now().subtract(Duration(days: 6))))),
        ],
      ),
    );
  }
}

class _OverviewCards extends StatelessWidget {
  final LifetimeProductivityStats stats;

  const _OverviewCards({required this.stats});

  @override
  Widget build(BuildContext context) {
    return _TimelineSection(
      title: 'Productivity overview',
      child: _StatsGrid(
        tiles: [
          _StatTile(label: 'Active days', value: _formatInt(stats.activeDays)),
          _StatTile(
              label: 'Completed tasks',
              value: _formatInt(stats.totalCompletedTasks)),
          _StatTile(
              label: 'Routine completions',
              value: _formatInt(stats.routineCompletions)),
          _StatTile(
              label: 'Project phases done',
              value: _formatInt(stats.projectPhasesCompleted)),
          _StatTile(
              label: 'Points and level',
              value: '${_formatInt(stats.xp)} pts · Lv ${stats.level}'),
          _StatTile(
              label: 'Median score',
              value: '${stats.medianProductivity.toStringAsFixed(1)}%'),
        ],
      ),
    );
  }
}

class _RewardMoneyCard extends StatefulWidget {
  final HiveService hiveService;

  const _RewardMoneyCard({required this.hiveService});

  @override
  State<_RewardMoneyCard> createState() => _RewardMoneyCardState();
}

class _RewardMoneyCardState extends State<_RewardMoneyCard> {
  HiveService get hiveService => widget.hiveService;
  bool _dialogOpen = false;

  @override
  Widget build(BuildContext context) {
    final summary = hiveService.getRewardMoneySummary();
    final goals = summary.goals;
    final history = summary.ledger.take(5).toList();

    return _TimelineSection(
      title: 'Personal Reward Tracking',
      trailing: Text('10 points = ₹1',
          style: TextStyle(
              color: Colors.green.shade800, fontWeight: FontWeight.w600)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Card(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                'Personal tracking only. Recording spending does not transfer money or provide a payout.',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSecondaryContainer,
                ),
              ),
            ),
          ),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _RewardStat(
                  label: 'Total Points',
                  value: _formatInt(summary.totalPoints)),
              _RewardStat(
                  label: 'Reward Money Earned',
                  value: _formatRupees(summary.earnedRupees)),
              _RewardStat(
                  label: 'Available Balance',
                  value: _formatRupees(summary.availableRupees),
                  color: Colors.green.shade700),
              _RewardStat(
                  label: 'Recorded spending',
                  value: _formatRupees(summary.usedRupees),
                  color: Colors.deepOrange.shade700),
            ],
          ),
          SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: () => _showWithdrawDialog(context, summary),
                icon: Icon(Icons.payments_outlined),
                label: Text('Record spending'),
              ),
              SizedBox(
                width: 140,
                child: OutlinedButton.icon(
                  onPressed: () => _showGoalDialog(context),
                  icon: Icon(Icons.flag_outlined),
                  label: Text('Add Goal',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
          ),
          SizedBox(height: 16),
          Text('Reward Goals',
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurface)),
          SizedBox(height: 8),
          if (goals.isEmpty)
            Container(
              width: double.infinity,
              padding: EdgeInsets.all(14),
              decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: Colors.black12)),
              child: Text(
                  'Create a personal reward goal, then fund it from your offline balance.',
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
            )
          else
            ...goals.map((goal) => Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: _RewardGoalTile(
                    goal: goal,
                    availableBalance: summary.availableRupees,
                    onFund: () => _showFundGoalDialog(context, goal),
                    onEdit: () => _showGoalDialog(context, goal),
                  ),
                )),
          SizedBox(height: 10),
          Text('Money History',
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurface)),
          SizedBox(height: 8),
          if (history.isEmpty)
            Text(
                'No spending or goal funding recorded yet. Earn points, then track your personal goals.',
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.onSurfaceVariant))
          else
            ...history.map((entry) => ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor:
                        entry.type == RewardLedgerEntry.typeGoalFunding
                            ? Colors.blue.shade50
                            : Colors.orange.shade50,
                    child: Icon(
                        entry.type == RewardLedgerEntry.typeGoalFunding
                            ? Icons.flag_outlined
                            : Icons.receipt_long_outlined,
                        color: Theme.of(context).colorScheme.primary),
                  ),
                  title: Text(
                      '${_formatRupees(entry.amountRupees)} ${entry.type == RewardLedgerEntry.typeGoalFunding ? 'added to ${entry.goalName}' : 'spending recorded'}',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(
                      '${_formatDate(entry.date)} • ${entry.reason}${entry.note.isEmpty ? '' : ' • ${entry.note}'}\nBalance left: ${_formatRupees(entry.balanceAfter)}'),
                )),
        ],
      ),
    );
  }

  Future<void> _showRewardDialog(
    BuildContext context, {
    required String title,
    required Widget Function(BuildContext, StateSetter, bool) fields,
    required Widget Function(VoidCallback?) submitButton,
    required Future<void> Function() save,
    required String operation,
    required String failureMessage,
    String? successMessage,
    bool Function()? validate,
    bool lockAfterFailure = false,
  }) async {
    if (_dialogOpen) return;
    _dialogOpen = true;
    var saving = false;
    var failed = false;
    try {
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => PopScope(
            canPop: !saving,
            child: AlertDialog(
              title: Text(title),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (failed)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(failureMessage),
                      ),
                    fields(dialogContext, setDialogState,
                        saving || (failed && lockAfterFailure)),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                if (saving) const Text('Saving…'),
                submitButton(saving
                    ? null
                    : () async {
                        if (saving || validate?.call() == false) return;
                        setDialogState(() {
                          saving = true;
                          failed = false;
                        });
                        try {
                          await save();
                        } catch (error, stackTrace) {
                          recordRecoveryFailure(operation, error, stackTrace);
                          failed = true;
                        } finally {
                          if (dialogContext.mounted) {
                            setDialogState(() => saving = false);
                          }
                        }
                        if (!failed &&
                            dialogContext.mounted &&
                            ModalRoute.of(dialogContext)?.isCurrent == true) {
                          Navigator.pop(dialogContext, true);
                        }
                      }),
              ],
            ),
          ),
        ),
      );
      if (saved == true && successMessage != null && context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(successMessage)));
      }
    } finally {
      _dialogOpen = false;
    }
  }

  Future<void> _showWithdrawDialog(
      BuildContext context, RewardMoneySummary summary) async {
    var amountText = '';
    var reason = '';
    var goalName = '';
    var note = '';
    final formKey = GlobalKey<FormState>();
    final operationId = newEntityId();
    await _showRewardDialog(
      context,
      title: 'Record spending',
      operation: 'rewards.spending.save',
      failureMessage:
          'Could not confirm spending. Retry or cancel to review your history.',
      successMessage: 'Spending recorded',
      lockAfterFailure: true,
      validate: () => formKey.currentState?.validate() == true,
      save: () => hiveService.withdrawRewardMoney(
        amountRupees: int.parse(amountText.trim()),
        reason: reason.trim(),
        goalName: goalName.trim(),
        note: note.trim(),
        operationId: operationId,
      ),
      submitButton: (onPressed) => FilledButton(
          onPressed: onPressed, child: const Text('Save spending')),
      fields: (_, __, locked) => Form(
        key: formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
                'Personal tracking only. Recording spending does not transfer money or provide a payout.'),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                  'Available: ${_formatRupees(summary.availableRupees)}',
                  style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            TextFormField(
              readOnly: locked,
              onChanged: (value) => amountText = value,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: 'Amount (₹)'),
              validator: (value) {
                final amount = int.tryParse(value?.trim() ?? '');
                if (amount == null || amount <= 0) {
                  return 'Enter a whole amount greater than zero';
                }
                if (amount > summary.availableRupees) {
                  return 'Amount exceeds your available reward budget';
                }
                return null;
              },
            ),
            TextFormField(
              readOnly: locked,
              onChanged: (value) => reason = value,
              decoration: InputDecoration(labelText: 'Reason'),
              validator: (value) => value == null || value.trim().isEmpty
                  ? 'Enter a reason'
                  : null,
            ),
            TextField(
                readOnly: locked,
                onChanged: (value) => goalName = value,
                decoration:
                    InputDecoration(labelText: 'Goal linked (optional)')),
            TextField(
                readOnly: locked,
                onChanged: (value) => note = value,
                maxLines: 2,
                decoration: InputDecoration(labelText: 'Note')),
          ],
        ),
      ),
    );
  }

  Future<void> _showFundGoalDialog(
      BuildContext context, RewardGoal goal) async {
    final summary = hiveService.getRewardMoneySummary();
    var amountText = '';
    var note = '';
    final formKey = GlobalKey<FormState>();
    final operationId = newEntityId();
    await _showRewardDialog(
      context,
      title: 'Add Money to ${goal.name}',
      operation: 'rewards.funding.save',
      failureMessage:
          'Could not confirm goal funding. Retry or cancel to review your history.',
      successMessage: 'Goal funding saved',
      lockAfterFailure: true,
      validate: () => formKey.currentState?.validate() == true,
      save: () => hiveService.fundRewardGoal(
        goal: goal,
        amountRupees: int.parse(amountText.trim()),
        note: note.trim(),
        operationId: operationId,
      ),
      submitButton: (onPressed) =>
          ElevatedButton(onPressed: onPressed, child: const Text('Add Money')),
      fields: (_, __, locked) => Form(
        key: formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                'Available: ${_formatRupees(summary.availableRupees)} • Remaining: ${_formatRupees(goal.remainingAmountRupees)}',
                style: TextStyle(fontWeight: FontWeight.w600)),
            TextFormField(
                readOnly: locked,
                onChanged: (value) => amountText = value,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: 'Amount (₹)'),
                validator: (value) {
                  final amount = int.tryParse(value?.trim() ?? '');
                  if (amount == null || amount <= 0) {
                    return 'Enter a whole amount greater than zero';
                  }
                  if (amount > summary.availableRupees) {
                    return 'Amount exceeds your available reward budget';
                  }
                  return null;
                }),
            TextField(
                readOnly: locked,
                onChanged: (value) => note = value,
                decoration: InputDecoration(labelText: 'Note (Optional)')),
          ],
        ),
      ),
    );
  }

  Future<void> _showGoalDialog(BuildContext context, [RewardGoal? goal]) async {
    var name = goal?.name ?? '';
    var targetText = goal == null ? '' : '${goal.targetAmountRupees}';
    var description = goal?.description ?? '';
    final deadline = goal?.deadline;
    var deadlineText = deadline == null ? '' : _formatIsoDate(deadline);
    var priority = goal?.priority ?? 'Medium';
    var imagePath = goal?.imagePath ?? '';
    final now = DateTime.now();
    final base = goal ??
        RewardGoal(
          id: 'goal_${now.microsecondsSinceEpoch}',
          name: 'Reward Goal',
          targetAmountRupees: 0,
          createdAt: now,
        );
    var picking = false;
    Future<void> pick(BuildContext dialog, StateSetter setDialogState,
        ImageSource source) async {
      if (picking) return;
      setDialogState(() => picking = true);
      try {
        final path = await _pickGoalImage(dialog, source);
        if (path != null &&
            dialog.mounted &&
            ModalRoute.of(dialog)?.isCurrent == true) {
          imagePath = path;
        }
      } finally {
        if (dialog.mounted) setDialogState(() => picking = false);
      }
    }

    await _showRewardDialog(
      context,
      title: goal == null ? 'Create Reward Goal' : 'Edit Reward Goal',
      operation: 'rewards.goal.save',
      failureMessage: 'Could not save the goal. Please retry.',
      validate: () => !picking,
      submitButton: (onPressed) =>
          ElevatedButton(onPressed: onPressed, child: const Text('Save Goal')),
      save: () {
        final target = int.tryParse(targetText.trim()) ?? 0;
        final updatedDeadline = DateTime.tryParse(deadlineText.trim());
        final images = imagePath == base.imagePath
            ? base.images
            : [
                if (imagePath.isNotEmpty)
                  RewardGoalImage(path: imagePath, dateAdded: DateTime.now()),
                ...base.images.where((image) =>
                    image.path != base.imagePath && image.path != imagePath),
              ];
        return hiveService.saveRewardGoal(base.copyWith(
          name: name.trim().isEmpty ? 'Reward Goal' : name.trim(),
          targetAmountRupees: target,
          imagePath: imagePath,
          images: images,
          description: description.trim(),
          deadline: updatedDeadline,
          clearDeadline: updatedDeadline == null,
          priority: priority,
        ));
      },
      fields: (context, setDialogState, locked) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
              readOnly: locked,
              initialValue: name,
              onChanged: (value) => name = value,
              decoration: InputDecoration(labelText: 'Goal Name')),
          TextFormField(
              readOnly: locked,
              initialValue: targetText,
              onChanged: (value) => targetText = value,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: 'Target Amount (₹)')),
          TextFormField(
              readOnly: locked,
              initialValue: description,
              onChanged: (value) => description = value,
              maxLines: 2,
              decoration: InputDecoration(labelText: 'Description')),
          TextFormField(
              readOnly: locked,
              initialValue: deadlineText,
              onChanged: (value) => deadlineText = value,
              decoration: InputDecoration(
                  labelText: 'Deadline (YYYY-MM-DD, Optional)')),
          DropdownButtonFormField<String>(
            initialValue: priority,
            decoration: InputDecoration(labelText: 'Priority'),
            items: ['Low', 'Medium', 'High']
                .map((value) =>
                    DropdownMenuItem(value: value, child: Text(value)))
                .toList(),
            onChanged: locked
                ? null
                : (value) => setDialogState(() => priority = value ?? priority),
          ),
          SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: locked || picking
                    ? null
                    : () => pick(context, setDialogState, ImageSource.gallery),
                icon: Icon(Icons.photo_library_outlined),
                label: Text('Choose from Gallery'),
              ),
              OutlinedButton.icon(
                onPressed: locked || picking
                    ? null
                    : () => pick(context, setDialogState, ImageSource.camera),
                icon: Icon(Icons.photo_camera_outlined),
                label: Text('Take Photo'),
              ),
              if (imagePath.isNotEmpty)
                TextButton.icon(
                    onPressed: locked || picking
                        ? null
                        : () => setDialogState(() => imagePath = ''),
                    icon: Icon(Icons.delete_outline),
                    label: Text('Remove Image')),
            ],
          ),
          if (imagePath.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: 10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: SizedBox(
                    width: 360,
                    height: 120,
                    child: kIsWeb
                        ? const Center(child: Text('Image preview unavailable'))
                        : Image.file(File(imagePath),
                            width: 360,
                            height: 120,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Center(
                                child: Text('Image preview unavailable')))),
              ),
            ),
        ],
      ),
    );
  }

  Future<String?> _pickGoalImage(
      BuildContext context, ImageSource source) async {
    try {
      return await pickDurableImage(source,
          persist: hiveService.persistPickedImage);
    } catch (error, stackTrace) {
      recordRecoveryFailure('rewards.attachment.pick', error, stackTrace);
      if (!context.mounted) return null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(imageAttachmentFailureMessage(error, source))));
      return null;
    }
  }
}

class _RewardStat extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;

  const _RewardStat({required this.label, required this.value, this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 156,
      padding: EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.black12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: responsiveFont(context, 12),
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w800)),
          SizedBox(height: 6),
          Text(value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: color ?? Theme.of(context).colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                  fontSize: responsiveFont(context, 18))),
        ],
      ),
    );
  }
}

class _RewardGoalTile extends StatelessWidget {
  final RewardGoal goal;
  final int availableBalance;
  final VoidCallback onFund;
  final VoidCallback onEdit;

  const _RewardGoalTile(
      {required this.goal,
      required this.availableBalance,
      required this.onFund,
      required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final image = ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: goal.imagePath.isEmpty || kIsWeb
          ? Container(
              width: 58,
              height: 58,
              color: Theme.of(context).colorScheme.surface,
              child: Icon(Icons.flag_outlined,
                  color: Theme.of(context).colorScheme.primary))
          : Image.file(File(goal.imagePath),
              width: 58,
              height: 58,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(
                  width: 58,
                  height: 58,
                  color: Theme.of(context).colorScheme.surface,
                  child: Icon(Icons.flag_outlined))),
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(toTitleCase(goal.name),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface)),
        SizedBox(height: 4),
        Text(
          '${_formatRupees(goal.savedAmountRupees)} / ${_formatRupees(goal.targetAmountRupees)} • Remaining ${_formatRupees(goal.remainingAmountRupees)}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
              value: goal.progress,
              minHeight: 8,
              backgroundColor: Colors.black12,
              color: goal.isCompleted
                  ? Colors.green
                  : Theme.of(context).colorScheme.primary),
        ),
        SizedBox(height: 6),
        Text(
            '${(goal.progress * 100).round()}% completed • ${goal.priority} priority',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: Colors.black45)),
      ],
    );
    final actions = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        TextButton(
            onPressed: onEdit,
            child: Text('Edit', maxLines: 1, overflow: TextOverflow.ellipsis)),
        ElevatedButton(
            onPressed:
                availableBalance > 0 && !goal.isCompleted ? onFund : null,
            child: Text('Add ₹', maxLines: 1, overflow: TextOverflow.ellipsis)),
      ],
    );

    return Container(
      padding: EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface.withAlpha(230),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: Theme.of(context).colorScheme.primary.withAlpha(36))),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 360) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                image,
                SizedBox(height: 10),
                details,
                SizedBox(height: 10),
                actions,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              image,
              SizedBox(width: 12),
              Expanded(child: details),
              SizedBox(width: 8),
              actions,
            ],
          );
        },
      ),
    );
  }
}

class _TrendCard extends StatelessWidget {
  final List<ProductivitySnapshot> snapshots;
  final String selectedRange;
  final ValueChanged<String> onRangeChanged;
  final ValueChanged<ProductivitySnapshot> onTapSnapshot;

  const _TrendCard(
      {required this.snapshots,
      required this.selectedRange,
      required this.onRangeChanged,
      required this.onTapSnapshot});

  @override
  Widget build(BuildContext context) {
    final recordedDays =
        '${snapshots.length} recorded ${snapshots.length == 1 ? 'day' : 'days'}';
    final chartSummary = snapshots.isEmpty
        ? 'No productivity values are available yet.'
        : () {
            final latest = snapshots.last;
            final high = snapshots.reduce(
                (a, b) => a.productivityScore >= b.productivityScore ? a : b);
            return '$recordedDays. Latest: '
                '${latest.productivityScore.toStringAsFixed(1)}% productivity '
                'on ${_formatDate(latest.date)}. Highest: '
                '${high.productivityScore.toStringAsFixed(1)}% on '
                '${_formatDate(high.date)}. Expand chart values to open daily details.';
          }();
    const ranges = {
      'Last 7 Days': 'Last 7 days',
      'Last 30 Days': 'Last 30 days',
      'Last 90 Days': 'Last 90 days',
      'Last Year': 'Last year',
      'All Time': 'All time',
    };
    return _TimelineSection(
      title: 'Productivity trend',
      trailing: DropdownButton<String>(
        value: selectedRange,
        underline: const SizedBox.shrink(),
        items: [
          for (final range in ranges.entries)
            DropdownMenuItem(value: range.key, child: Text(range.value)),
        ],
        onChanged: (value) {
          if (value != null) onRangeChanged(value);
        },
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Semantics(
          container: true,
          label: chartSummary,
          child: ExcludeSemantics(
            child: SizedBox(
              height: 208,
              child: snapshots.isEmpty
                  ? Center(
                      child: Text('Complete tasks to build your trend line.'))
                  : Row(
                      children: [
                        SizedBox(
                          width: MediaQuery.textScalerOf(context).scale(44),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(0, 0, 8, 24),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                for (final value in [100, 75, 50, 25, 0])
                                  Text(
                                    '$value%',
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          child: CustomPaint(
                            painter: _TrendPainter(
                              snapshots,
                              Theme.of(context).colorScheme.primary,
                              Theme.of(context).colorScheme.outlineVariant,
                            ),
                            child: SizedBox.expand(),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
        if (snapshots.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              chartSummary,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (snapshots.isNotEmpty)
          ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('View chart values'),
              subtitle: Text(recordedDays),
              children: snapshots
                  .map((snapshot) => ListTile(
                        title: Text(_formatDate(snapshot.date)),
                        subtitle: Text(
                            '${snapshot.productivityScore.toStringAsFixed(1)}% productivity, ${snapshot.totalPoints} points'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => onTapSnapshot(snapshot),
                      ))
                  .toList()),
      ]),
    );
  }
}

class _HeatMapCard extends StatelessWidget {
  final List<ProductivitySnapshot> snapshots;
  final ValueChanged<ProductivitySnapshot> onTapSnapshot;

  const _HeatMapCard({required this.snapshots, required this.onTapSnapshot});

  @override
  Widget build(BuildContext context) {
    final byKey = {
      for (final snapshot in snapshots) _dateKey(snapshot.date): snapshot
    };
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day)
        .subtract(Duration(days: 364));
    return _TimelineSection(
      title: 'Calendar Heat Map',
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: List.generate(365, (index) {
          final date = start.add(Duration(days: index));
          final snapshot = byKey[_dateKey(date)];
          final color = _heatColor(snapshot?.productivityScore ?? -1);
          return Tooltip(
            message: snapshot == null
                ? '${_formatDate(date)}: no score'
                : '${_formatDate(date)}: ${snapshot.productivityScore.toStringAsFixed(1)}%',
            child: InkWell(
              onTap: snapshot == null ? null : () => onTapSnapshot(snapshot),
              borderRadius: BorderRadius.circular(3),
              child: Container(
                width: 13,
                height: 13,
                decoration: BoxDecoration(
                    color: color, borderRadius: BorderRadius.circular(3)),
              ),
            ),
          );
        }),
      ),
    );
  }
}

class _ReportsCard extends StatelessWidget {
  final List<ProductivitySnapshot> snapshots;

  const _ReportsCard({required this.snapshots});

  @override
  Widget build(BuildContext context) {
    final monthly = _groupAverage(
        snapshots, (date) => '${_monthName(date.month)} ${date.year}');
    final yearly = _groupAverage(snapshots, (date) => '${date.year}');
    return _TimelineSection(
      title: 'Monthly & Yearly Reports',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Monthly', style: TextStyle(fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          if (monthly.isEmpty) Text('No monthly reports yet.'),
          ...monthly.take(4).map(
              (entry) => _ReportRow(label: entry.key, report: entry.value)),
          SizedBox(height: 12),
          Text('Yearly', style: TextStyle(fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          if (yearly.isEmpty) Text('No yearly reports yet.'),
          ...yearly.take(4).map(
              (entry) => _ReportRow(label: entry.key, report: entry.value)),
        ],
      ),
    );
  }

  List<MapEntry<String, _ProductivityReport>> _groupAverage(
      List<ProductivitySnapshot> snapshots,
      String Function(DateTime date) labelFor) {
    final groups = <String, List<ProductivitySnapshot>>{};
    for (final snapshot in snapshots) {
      groups
          .putIfAbsent(labelFor(snapshot.date), () => <ProductivitySnapshot>[])
          .add(snapshot);
    }
    final entries = groups.entries
        .map((entry) =>
            MapEntry(entry.key, _ProductivityReport.fromSnapshots(entry.value)))
        .toList();
    entries.sort((a, b) => b.value.latestDate.compareTo(a.value.latestDate));
    return entries;
  }
}

class _HistoryList extends StatelessWidget {
  final List<ProductivitySnapshot> snapshots;
  final ValueChanged<ProductivitySnapshot> onTapSnapshot;

  const _HistoryList({required this.snapshots, required this.onTapSnapshot});

  @override
  Widget build(BuildContext context) {
    return _TimelineSection(
      title: 'Daily Productivity Journal',
      child: Column(
        children: snapshots.isEmpty
            ? [
                Text(
                    'Daily records will appear here automatically after tasks are completed.')
              ]
            : [
                _DailyHistoryHeader(),
                ...snapshots.take(30).map((snapshot) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(
                          backgroundColor:
                              _heatColor(snapshot.productivityScore),
                          child: Text('${snapshot.productivityScore.round()}%',
                              style: TextStyle(
                                  fontSize: 11, color: Colors.white))),
                      title: Text(_formatDate(snapshot.date),
                          style: TextStyle(fontWeight: FontWeight.w800)),
                      subtitle: Text(
                          'Points: ${_formatInt(snapshot.totalPoints)} (bonus +${_formatInt(snapshot.streakBonusPoints)}) • Productivity: ${snapshot.productivityScore.toStringAsFixed(1)}% • ${snapshot.rating}'),
                      trailing: Icon(Icons.chevron_right),
                      onTap: () => onTapSnapshot(snapshot),
                    )),
              ],
      ),
    );
  }
}

class _DailyHistoryHeader extends StatelessWidget {
  const _DailyHistoryHeader();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: Colors.black12))),
      child: Row(
        children: [
          SizedBox(
              width: 48,
              child: Text('Score',
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurfaceVariant))),
          Expanded(
              flex: 2,
              child: Text('Date',
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurfaceVariant))),
          Expanded(
              flex: 3,
              child: Text('Points • Productivity • Rating',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurfaceVariant))),
        ],
      ),
    );
  }
}

class _TimelineSection extends StatelessWidget {
  final String title;
  final Widget child;
  final Widget? trailing;

  const _TimelineSection(
      {required this.title, required this.child, this.trailing});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final titleWidget = Semantics(
                  header: true,
                  child: Text(title, style: theme.textTheme.titleMedium),
                );
                if (trailing == null) return titleWidget;
                if (constraints.maxWidth < 340) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [titleWidget, SizedBox(height: 8), trailing!],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: titleWidget),
                    SizedBox(width: 8),
                    Flexible(
                        child: Align(
                            alignment: Alignment.centerRight,
                            child: trailing!)),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class _StatsGrid extends StatelessWidget {
  const _StatsGrid({required this.tiles});

  final List<_StatTile> tiles;

  @override
  Widget build(BuildContext context) {
    const spacing = 16.0;
    final preferredWidth = MediaQuery.textScalerOf(context).scale(128);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxColumns = tiles.length == 6 ? 3 : 4;
        final columns =
            ((constraints.maxWidth + spacing) / (preferredWidth + spacing))
                .floor()
                .clamp(1, maxColumns);
        final width =
            ((constraints.maxWidth - spacing * (columns - 1)) / columns)
                .floorToDouble();
        return Wrap(
          spacing: spacing,
          runSpacing: 16,
          children: [
            for (final tile in tiles) SizedBox(width: width, child: tile),
          ],
        );
      },
    );
  }
}

class _StatTile extends StatelessWidget {
  final String label;
  final String value;

  const _StatTile({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.bodySmall),
        const SizedBox(height: 4),
        Text(value, style: theme.textTheme.headlineSmall),
      ],
    );
  }
}

class _ReportRow extends StatelessWidget {
  final String label;
  final _ProductivityReport report;

  const _ReportRow({required this.label, required this.report});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: 8),
      child: Text(
          '$label • Avg ${report.average.toStringAsFixed(1)}% • High ${report.highest.toStringAsFixed(1)}% • Low ${report.lowest.toStringAsFixed(1)}% • ${report.totalPoints} pts • ${_formatHours(report.focusHours)} • ${report.completedTasks} tasks'),
    );
  }
}

class _TrendPainter extends CustomPainter {
  final List<ProductivitySnapshot> snapshots;

  _TrendPainter(
    this.snapshots,
    this.primary,
    this.axisColor,
  );
  final Color primary;
  final Color axisColor;

  @override
  void paint(Canvas canvas, Size size) {
    final axisPaint = Paint()
      ..color = axisColor
      ..strokeWidth = 1;
    final linePaint = Paint()
      ..color = primary
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final fillPaint = Paint()
      ..color = primary.withAlpha(20)
      ..style = PaintingStyle.fill;
    final chart = Rect.fromLTWH(0, 8, size.width, size.height - 32);

    for (final pct in [0, 25, 50, 75, 100]) {
      final y = chart.bottom - (pct / 100 * chart.height);
      canvas.drawLine(Offset(chart.left, y), Offset(chart.right, y), axisPaint);
    }

    if (snapshots.length == 1) {
      final y = chart.bottom -
          (snapshots.first.productivityScore / 100 * chart.height);
      canvas.drawCircle(
          Offset(chart.center.dx, y), 5, Paint()..color = primary);
      return;
    }

    final path = Path();
    final fillPath = Path();
    for (var i = 0; i < snapshots.length; i++) {
      final x =
          chart.left + (i / math.max(1, snapshots.length - 1)) * chart.width;
      final y =
          chart.bottom - (snapshots[i].productivityScore / 100 * chart.height);
      if (i == 0) {
        path.moveTo(x, y);
        fillPath.moveTo(x, chart.bottom);
        fillPath.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
    }
    fillPath.lineTo(chart.right, chart.bottom);
    fillPath.close();
    canvas.drawPath(fillPath, fillPaint);
    canvas.drawPath(path, linePaint);
  }

  @override
  bool shouldRepaint(covariant _TrendPainter oldDelegate) =>
      oldDelegate.snapshots != snapshots ||
      oldDelegate.primary != primary ||
      oldDelegate.axisColor != axisColor;
}

class _ProductivityReport {
  final DateTime latestDate;
  final double average;
  final double highest;
  final double lowest;
  final int totalPoints;
  final double focusHours;
  final int completedTasks;

  _ProductivityReport(
      {required this.latestDate,
      required this.average,
      required this.highest,
      required this.lowest,
      required this.totalPoints,
      required this.focusHours,
      required this.completedTasks});

  factory _ProductivityReport.fromSnapshots(
      List<ProductivitySnapshot> snapshots) {
    final sorted = snapshots.toList()..sort((a, b) => a.date.compareTo(b.date));
    return _ProductivityReport(
      latestDate: sorted.last.date,
      average: sorted.fold<double>(
              0, (sum, snapshot) => sum + snapshot.productivityScore) /
          sorted.length,
      highest:
          sorted.map((snapshot) => snapshot.productivityScore).reduce(math.max),
      lowest:
          sorted.map((snapshot) => snapshot.productivityScore).reduce(math.min),
      totalPoints:
          sorted.fold<int>(0, (sum, snapshot) => sum + snapshot.totalPoints),
      focusHours: sorted.fold<double>(
          0, (sum, snapshot) => sum + snapshot.focusedHours),
      completedTasks:
          sorted.fold<int>(0, (sum, snapshot) => sum + snapshot.completedTasks),
    );
  }
}

class _PointAchievement {
  final int points;
  final String emoji;
  final String name;

  _PointAchievement(this.points, this.emoji, this.name);
}

final _pointAchievements = [
  _PointAchievement(1000, '🌱', 'Beginner'),
  _PointAchievement(5000, '🎯', 'Focused'),
  _PointAchievement(10000, '💪', 'Consistent'),
  _PointAchievement(25000, '🚀', 'Achiever'),
  _PointAchievement(50000, '🔥', 'Momentum Master'),
  _PointAchievement(100000, '👑', 'Legend'),
  _PointAchievement(250000, '💎', 'Grandmaster'),
  _PointAchievement(500000, '🌟', 'Productivity Titan'),
];

_PointAchievement _achievementForPoints(int points) {
  var current = _pointAchievements.first;
  for (final achievement in _pointAchievements) {
    if (points >= achievement.points) current = achievement;
  }
  return current;
}

_PointAchievement? _nextAchievementForPoints(int points) {
  for (final achievement in _pointAchievements) {
    if (points < achievement.points) return achievement;
  }
  return null;
}

int _pointsSince(List<ProductivitySnapshot> snapshots, DateTime start) {
  final startDay = DateTime(start.year, start.month, start.day);
  return snapshots
      .where((snapshot) =>
          !DateTime(snapshot.date.year, snapshot.date.month, snapshot.date.day)
              .isBefore(startDay))
      .fold<int>(0, (sum, snapshot) => sum + snapshot.totalPoints);
}

String _formatInt(int value) {
  final text = value.toString();
  final buffer = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    final remaining = text.length - i;
    buffer.write(text[i]);
    if (remaining > 1 && remaining % 3 == 1) buffer.write(',');
  }
  return buffer.toString();
}

String _formatRupees(int value) => '₹${_formatInt(value)}';

Color _heatColor(double score) {
  if (score < 0) return Colors.grey.shade200;
  if (score >= 90) return Color(0xFF1B5E20);
  if (score >= 80) return Color(0xFF43A047);
  if (score >= 60) return Color(0xFFFDD835);
  if (score >= 40) return Color(0xFFFF9800);
  return Color(0xFFE53935);
}

String _dateKey(DateTime date) => date.toIso8601String().split('T').first;

String _formatDate(DateTime date) =>
    '${date.day} ${_monthName(date.month)} ${date.year}';

String _formatHours(double hours) {
  if (hours == 0) return '0 hrs';
  final whole = hours.floor();
  final minutes = ((hours - whole) * 60).round();
  if (whole == 0) return '$minutes min';
  if (minutes == 0) return '$whole hrs';
  return '$whole hrs $minutes min';
}

String _monthName(int month) {
  const names = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec'
  ];
  return names[(month - 1).clamp(0, 11).toInt()];
}

String _formatIsoDate(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
