import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:momentum/models/rank_profile.dart';
import 'package:momentum/models/task_model.dart';
import 'package:momentum/models/task_step.dart';
import 'package:momentum/services/hive_service.dart';

const schemaVersionKey = '__meta_schema_version__';

class UpgradeManifest {
  UpgradeManifest(this.schema, this.counts, this.records);

  factory UpgradeManifest.fromJson(String source) {
    final json = jsonDecode(source) as Map<String, dynamic>;
    return UpgradeManifest(
      json['schema'] as int,
      (json['counts'] as Map).cast<String, int>(),
      (json['records'] as Map).cast<String, Object?>(),
    );
  }

  final int schema;
  final Map<String, int> counts;
  final Map<String, Object?> records;

  String get _content => jsonEncode({'counts': counts, 'records': records});

  String get digest => sha256.convert(utf8.encode(_content)).toString();

  String toJson() =>
      jsonEncode({'schema': schema, 'counts': counts, 'records': records});

  void verifyAgainst(UpgradeManifest baseline, {required int expectedSchema}) {
    require(baseline.schema == 4 && schema == expectedSchema, 'Hive schema');
    require(counts.values.every((count) => count > 0),
        'all fixture categories seeded');
    require(_content == baseline._content, 'full data manifest matched');
  }

  static Future<UpgradeManifest> capture(HiveService storage, Box<List> box,
      {required Directory cache,
      required bool migrated,
      required DateTime rankDate}) async {
    final attachments = Directory(
        '${File(box.path!).parent.path}${Platform.pathSeparator}attachments');
    final normalizer = _StoredValueEncoder(cache, attachments, migrated);
    final keys = box.keys.where((key) => key != schemaVersionKey).toList()
      ..sort((a, b) => jsonEncode(a).compareTo(jsonEncode(b)));
    final records = <String, Object?>{
      for (final key in keys)
        'hive:${jsonEncode(key)}': await normalizer.encode(box.get(key))
    };
    final tasks = keys
        .whereType<String>()
        .where((key) => DateTime.tryParse(key) != null)
        .expand((key) => box.get(key)!.cast<Task>())
        .toList();
    final rank = RankProfile.calculate(
        username: storage.getUsername(),
        allTasksByDate: storage.getAllTasksByDate(),
        journalEntries: storage.getAllJournalEntries(),
        lifetimeStats: storage.getLifetimeProductivityStats(),
        now: rankDate);
    records['derived:rank'] = [
      rank.username,
      rank.currentRank.name,
      rank.nextRank?.name,
      rank.level,
      rank.xp,
      rank.currentLevelPoints,
      rank.pointsForNextLevel,
      rank.activeStreak,
      rank.longestStreak,
      rank.totalTasksCompleted,
      rank.importantTasksCompleted,
      rank.recurringTasksCompleted,
      rank.totalActiveDays,
      rank.completedGoalDays,
      rank.journalEntries,
      rank.reflectiveDays,
      rank.productivityScore,
      rank.completionRate,
    ];
    int countPrefix(String prefix) =>
        keys.whereType<String>().where((key) => key.startsWith(prefix)).length;
    final counts = {
      'tasks': tasks.length,
      'completed_tasks': tasks.where((task) => task.done).length,
      'subtasks':
          tasks.expand((task) => task.steps ?? const <TaskStep>[]).length,
      'nested_subtasks': tasks
          .expand((task) => task.steps ?? const <TaskStep>[])
          .where((step) => step.parentId != null)
          .length,
      'magic_todo': tasks.where((task) => task.magicEstimate != null).length +
          countPrefix('__meta_magic_'),
      'journals_and_drafts':
          countPrefix('__journal__') + countPrefix('__draft_journal_'),
      'journey': countPrefix('__journey__'),
      'productivity': countPrefix('__productivity_snapshot__'),
      'rank': 1,
      'rewards': countPrefix('__reward_'),
      'instructions': countPrefix('__instruction__'),
      'habit_and_streak_records':
          tasks.where((task) => task.repeatTask).length +
              storage
                  .getInstructions()
                  .fold<int>(0, (sum, rule) => sum + rule.history.length),
      'mottos': storage.getMotivationMottos().length,
      'profile': countPrefix('__meta_user_profile__'),
      'settings': countPrefix('__meta_dashboard_') +
          countPrefix('__meta_start_screen__') +
          countPrefix('__meta_follow_system_theme__') +
          countPrefix('__meta_adaptive_colors__'),
      'attachments': normalizer.digests.values.toSet().length,
      'pending_sync': countPrefix('__cloud_pending__'),
      'cloud_account': countPrefix('__meta_cloud_account__'),
      'unknown_legacy_records': countPrefix('__qa_unknown_legacy_record__'),
    };
    require(normalizer.digests.values.toSet().length == 3,
        'all distinct fixture attachments reachable');
    final schema = box.get(schemaVersionKey)?.single as int;
    return UpgradeManifest(schema, counts, records);
  }
}

class _StoredValueEncoder {
  _StoredValueEncoder(this.cache, this.attachments, this.migrated);

  final Directory cache;
  final Directory attachments;
  final bool migrated;
  final digests = <String, String>{};

  Future<Object?> encode(Object? value) async {
    if (value is String) {
      final legacy = value.startsWith(
          '${cache.path}${Platform.pathSeparator}qa-upgrade-attachment-');
      final durable =
          value.startsWith('${attachments.path}${Platform.pathSeparator}');
      if (!legacy && !durable) return value;
      require(!migrated || durable, 'attachment migrated to durable storage');
      final digest = digests[value] ??=
          (await sha256.bind(File(value).openRead()).single).toString();
      require(!durable || File(value).uri.pathSegments.last == digest,
          'attachment content matches its durable identifier');
      return {'attachment_sha256': digest};
    }
    if (value is DateTime) {
      return {'date_time': value.toIso8601String()};
    }
    if (value is Task) {
      return {'task': await encode(TaskAdapter.persistedFields(value))};
    }
    if (value is TaskStep) {
      return {'task_step': await encode(value.toMap())};
    }
    if (value is Map) {
      final entries = value.entries.toList()
        ..sort((a, b) => jsonEncode(a.key).compareTo(jsonEncode(b.key)));
      return {
        'map': [
          for (final entry in entries)
            [await encode(entry.key), await encode(entry.value)],
        ],
      };
    }
    if (value is List) {
      return [for (final item in value) await encode(item)];
    }
    if (value == null || value is num || value is bool) return value;
    throw StateError('Unsupported manifest value type ${value.runtimeType}');
  }
}

void require(bool passed, String check) {
  if (!passed) throw StateError('Synthetic upgrade check failed: $check');
}
