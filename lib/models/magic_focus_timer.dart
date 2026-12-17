/// The elapsed work time for one focus step, based on a monotonic clock.
class MagicFocusTimer {
  MagicFocusTimer({
    required this.plannedSeconds,
    int restoredSeconds = 0,
    Duration Function()? monotonicElapsed,
  })  : _elapsed = Duration(seconds: restoredSeconds),
        _now = monotonicElapsed ?? _systemClock();

  final int plannedSeconds;
  final Duration Function() _now;
  Duration _elapsed;
  Duration? _startedAt;

  static Duration Function() _systemClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  Duration get _total =>
      _elapsed + (_startedAt == null ? Duration.zero : _now() - _startedAt!);

  bool get isRunning => _startedAt != null;
  bool get hasProgress => isRunning || _elapsed > Duration.zero;
  int get elapsedSeconds => _total.inSeconds.clamp(0, plannedSeconds);
  bool get isExpired => elapsedSeconds == plannedSeconds;
  int? get actualMinutes =>
      elapsedSeconds == 0 ? null : (elapsedSeconds / 60).ceil();

  void start() {
    if (isRunning) return;
    if (isExpired) _elapsed = Duration.zero;
    _startedAt = _now();
  }

  void pause() {
    _elapsed = _total;
    _startedAt = null;
  }
}
