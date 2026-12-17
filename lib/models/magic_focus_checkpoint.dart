class MagicFocusCheckpoint {
  const MagicFocusCheckpoint({
    required this.sessionId,
    required this.taskId,
    required this.itemId,
    this.elapsedSeconds = 0,
    this.skippedIds = const [],
  });

  final String sessionId;
  final String taskId;
  final String itemId;
  final int elapsedSeconds;
  final List<String> skippedIds;

  Map<String, Object> toMap() => {
        'session': sessionId,
        'task': taskId,
        'item': itemId,
        'seconds': elapsedSeconds,
        'skipped': skippedIds,
      };

  factory MagicFocusCheckpoint.fromMap(Map map) => MagicFocusCheckpoint(
        sessionId: map['session'] as String,
        taskId: map['task'] as String,
        itemId: map['item'] as String,
        elapsedSeconds: map['seconds'] as int,
        skippedIds: (map['skipped'] as List).cast<String>(),
      );
}
