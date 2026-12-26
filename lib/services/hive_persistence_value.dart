import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../models/task_model.dart';
import '../models/task_step.dart';

/// Compares model fields and nested values at Hive's persistence precision.
bool sameHivePersistenceValue(Object? expected, Object? actual) {
  if (expected == null || actual == null) return expected == actual;
  if (expected is Task && actual is Task) {
    return sameHivePersistenceValue(TaskAdapter.persistedFields(expected),
        TaskAdapter.persistedFields(actual));
  }
  if (expected is TaskStep && actual is TaskStep) {
    return sameHivePersistenceValue(
      {...expected.toMap(), 'completed_at': expected.completedAt},
      {...actual.toMap(), 'completed_at': actual.completedAt},
    );
  }
  if (expected is DateTime && actual is DateTime) {
    return expected.isUtc == actual.isUtc &&
        expected.millisecondsSinceEpoch == actual.millisecondsSinceEpoch;
  }
  if (expected is List && actual is List) {
    if ((expected is Uint8List) != (actual is Uint8List) ||
        expected.length != actual.length) {
      return false;
    }
    return expected.indexed
        .every((entry) => sameHivePersistenceValue(entry.$2, actual[entry.$1]));
  }
  if (expected is Map && actual is Map) {
    if (expected.length != actual.length) return false;
    final other = actual.entries.iterator;
    return expected.entries.every((entry) =>
        other.moveNext() &&
        sameHivePersistenceValue(entry.key, other.current.key) &&
        sameHivePersistenceValue(entry.value, other.current.value));
  }
  if (expected is double && actual is double) {
    return expected.isNaN && actual.isNaN ||
        expected == actual && expected.isNegative == actual.isNegative;
  }
  return (expected is bool && actual is bool ||
          expected is int && actual is int ||
          expected is String && actual is String) &&
      expected == actual;
}

String hivePersistenceDigest(Map<dynamic, dynamic> records) =>
    sha256.convert(utf8.encode(jsonEncode(_digestValue(records)))).toString();

// Include type tags where JSON alone would lose information about Hive values.
Object? _digestValue(Object? value) => switch (value) {
      null || bool() || String() => value,
      int() => ['int', value.toString()],
      double() => ['double', value.toString()],
      DateTime() => ['date', value.isUtc, value.millisecondsSinceEpoch],
      Uint8List() => ['bytes', base64Encode(value)],
      Task() => ['task', _digestValue(TaskAdapter.persistedFields(value))],
      TaskStep() => [
          'step',
          _digestValue({...value.toMap(), 'completed_at': value.completedAt}),
        ],
      List() => ['list', value.map(_digestValue).toList()],
      Map() => [
          'map',
          [
            for (final entry in value.entries)
              [_digestValue(entry.key), _digestValue(entry.value)],
          ],
        ],
      _ => throw const FormatException('Unsupported Hive persistence value.'),
    };
