import 'dart:convert';

import 'package:flutter/foundation.dart';

enum RecoverySeverity { recoverable, unexpected, fatal }

final _packageFrame = RegExp(
  r'package:(?:momentum|flutter|hive|hive_flutter)/[a-zA-Z0-9_./]+\.dart:\d+(?::\d+)?',
);

/// Records failure context without serializing exception messages, widget
/// descriptions, function arguments, URLs, or local filesystem paths.
void recordRecoveryFailure(
  String operation,
  Object error,
  StackTrace? stackTrace, {
  RecoverySeverity severity = RecoverySeverity.recoverable,
  String? category,
  int? retryAttempt,
}) {
  final frames = _packageFrame
      .allMatches(stackTrace?.toString() ?? '')
      .take(8)
      .map((frame) => frame.group(0))
      .toList(growable: false);
  final event = jsonEncode({
    'timestamp': DateTime.now().toUtc().toIso8601String(),
    'operation': operation,
    'severity': severity.name,
    'exception': error.runtimeType.toString(),
    'category': category ?? severity.name,
    if (retryAttempt != null) 'retry_attempt': retryAttempt,
    'status': 'failed',
    'frames': frames,
  });
  debugPrint('momentum.recovery $event');
}
