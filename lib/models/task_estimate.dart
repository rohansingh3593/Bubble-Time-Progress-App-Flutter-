class TaskEstimate {
  static const maxMinutes = 72000;

  const TaskEstimate({
    required this.low,
    required this.likely,
    required this.high,
    required this.assumptions,
    required this.uncertainty,
    this.overridden = false,
  });

  final int low;
  final int likely;
  final int high;
  final String assumptions;
  final String uncertainty;
  final bool overridden;

  bool get isValid =>
      low > 0 &&
      low <= likely &&
      likely <= high &&
      high <= maxMinutes &&
      assumptions.trim().isNotEmpty &&
      uncertainty.trim().isNotEmpty;

  Map<String, Object> toMap() => {
        'low': low,
        'likely': likely,
        'high': high,
        'assumptions': assumptions,
        'uncertainty': uncertainty,
        'overridden': overridden,
      };

  static TaskEstimate? fromMap(Object? value) {
    if (value is! Map ||
        value['low'] is! int ||
        value['likely'] is! int ||
        value['high'] is! int ||
        value['assumptions'] is! String ||
        value['uncertainty'] is! String) {
      return null;
    }
    final estimate = TaskEstimate(
      low: value['low'] as int,
      likely: value['likely'] as int,
      high: value['high'] as int,
      assumptions: value['assumptions'] as String,
      uncertainty: value['uncertainty'] as String,
      overridden: value['overridden'] == true,
    );
    return estimate.isValid ? estimate : null;
  }
}
