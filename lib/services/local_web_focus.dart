part of 'hive_service.dart';

/// A standalone countdown, independent of Magic ToDo's step checkpoints.
/// The phone owns the deadline. Neither client writes once per second or
/// awards task points on expiry.
class DashboardFocus {
  static const presets = [300, 1500, 3000];

  final int duration;
  final int _milliseconds;
  final bool running;
  final int revision;

  int get remaining => (_milliseconds + 999) ~/ 1000;

  const DashboardFocus._(
    this.duration,
    this._milliseconds,
    this.running,
    this.revision,
  );

  static DashboardFocus _read(List? raw, int now) {
    if (raw == null) return const DashboardFocus._(1500, 1500000, false, 0);
    if (raw case [int duration, int left, int? deadline, int revision]) {
      if (presets.contains(duration) &&
          left > 0 &&
          left <= duration * 1000 &&
          revision >= 0) {
        if (deadline == null) {
          return DashboardFocus._(duration, left, false, revision);
        }
        // A control from before expiry must not affect the next session.
        if (deadline <= now) {
          return DashboardFocus._(duration, 0, false, revision + 1);
        }
        return DashboardFocus._(
            duration, min(deadline - now, left), true, revision);
      }
    }
    throw StateError('Invalid focus timer.');
  }

  Map<String, dynamic> toJson() => {
        'duration': duration,
        'remaining': remaining,
        'running': running,
        'revision': revision,
      };
}

extension LocalWebFocus on HiveService {
  static const _focusKey = '__meta_dashboard_focus__';

  DashboardFocus get dashboardFocus {
    _requireLocalWeb();
    return DashboardFocus._read(
      _box.get(_focusKey),
      DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> localWebSummary() {
    _requireLocalWeb();
    final name = getUsername();
    final first = name.split(RegExp(r'\s+')).first;
    final stats = getLifetimeProductivityStats();
    // Only a short given name, never a contact address, profile or biography.
    final safeName = name != 'Productivity Hero' &&
        RegExp(r"^\p{L}[\p{L}\p{M}’'-]{0,27}$", unicode: true).hasMatch(first);
    return {
      'firstName': safeName ? first : '',
      'streak': stats.currentStreak,
      'xp': stats.xp,
      'focusMinutes': (stats.totalFocusHours * 60).round(),
      'timer': dashboardFocus.toJson(),
    };
  }

  Future<void> localWebTimer(
    String action,
    int revision,
    int? seconds,
    bool Function() active,
  ) =>
      _localWebWrite(active, () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final current = DashboardFocus._read(_box.get(_focusKey), now);
        if (revision != current.revision) {
          throw StateError('The timer changed. Refresh and try again.');
        }
        if (seconds != null &&
            (action != 'reset' || !DashboardFocus.presets.contains(seconds))) {
          throw StateError('Choose a valid timer duration.');
        }
        final duration = seconds ?? current.duration;
        int left = current._milliseconds;
        int? deadline;
        switch (action) {
          case 'start':
            if (current.running) return;
            if (left == 0) left = duration * 1000;
            deadline = now + left;
          case 'pause':
            if (!current.running) return;
          case 'reset':
            left = duration * 1000;
          default:
            throw StateError('Unknown timer action.');
        }
        await _box.put(_focusKey, [duration, left, deadline, revision + 1]);
      });
}
