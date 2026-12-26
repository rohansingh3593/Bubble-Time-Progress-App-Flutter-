part of 'hive_service.dart';

class DailyTrackerChanged extends StateError {
  DailyTrackerChanged(this.current)
      : super('This entry changed. Review it and try again.');

  final Object? current;
}

/// The dashboard note and mood are independently editable. Neither reads from
/// nor modifies Journal, which stays private to the phone.
extension LocalWebWellness on HiveService {
  static const noteLimit = 1800;
  static const _emptyDay = <String, dynamic>{
    'water': 0,
    'mood': null,
    'energy': 0,
    'note': '',
  };

  String _wellnessKey(DateTime day) => '__dashboard_day__${_formatKey(day)}';

  static bool _validField(String field, Object? value) => switch (field) {
        'water' => value is int && value >= 0 && value <= 8,
        'mood' => value == null || value is int && value >= 0 && value <= 4,
        'energy' => value is int && value >= 0 && value <= 5,
        'note' => value is String && value.length <= noteLimit,
        _ => false,
      };

  Map<String, dynamic> localWebWellness(DateTime day) {
    _requireLocalWeb();
    return _readWellness(day);
  }

  // Called within an already-authorized week read or serialized write.
  Map<String, dynamic> _readWellness(DateTime day) {
    final record = _box.get(_wellnessKey(day));
    if (record == null) return {..._emptyDay};
    if (record case [Map values] when values.length == _emptyDay.length) {
      final fields = <String, dynamic>{};
      for (final field in _emptyDay.keys) {
        if (!_validField(field, values[field])) {
          throw StateError('Daily tracker data could not be read.');
        }
        fields[field] = values[field];
      }
      return fields;
    }
    throw StateError('Daily tracker data could not be read.');
  }

  /// Compare and update a single field inside the same queue used for planner
  /// writes. A concurrent water update must never replace a newer note.
  Future<void> localWebUpdateWellness(
    DateTime day,
    String field,
    Object? value,
    Object? expected,
    bool Function() active,
  ) =>
      _localWebWrite(active, () async {
        if (!isSupportedCalendarDate(day) ||
            !_validField(field, value) ||
            !_validField(field, expected)) {
          throw StateError('Check the daily tracker value and try again.');
        }
        final fields = _readWellness(day);
        if (fields[field] != expected) {
          throw DailyTrackerChanged(fields[field]);
        }
        if (value == expected) return;
        fields[field] = value;
        await _box.put(_wellnessKey(day), [fields]);
      });
}
