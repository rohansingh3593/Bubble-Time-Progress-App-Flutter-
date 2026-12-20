// This standalone probe reports actual time zone offsets to the console.
// ignore_for_file: avoid_print

import 'package:momentum/utils/calendar_dates.dart';

// Compile with dart compile js and run in Node with TZ set for each time zone.
void main() {
  final transitions = <(DateTime, DateTime)>[
    (DateTime(2024, 2, 28), DateTime(2024, 2, 29)),
    (DateTime(2024, 3, 31), DateTime(2024, 4, 1)),
    (DateTime(2024, 4, 7), DateTime(2024, 4, 8)),
    (DateTime(2024, 10, 6), DateTime(2024, 10, 7)),
    (DateTime(2024, 10, 27), DateTime(2024, 10, 28)),
    (DateTime(2024, 12, 31), DateTime(2025)),
  ];
  for (final (date, next) in transitions) {
    _expect(addCalendarDays(date, 1), next);
    _expect(addCalendarDays(next, -1), date);
    _expect(calendarDaysBetween(date, next), 1);
    print('${date.toIso8601String().split('T').first}: '
        '${date.timeZoneOffset} -> ${next.timeZoneOffset}');
  }

  final monday = DateTime(2024, 10, 21);
  _expect(addCalendarDays(monday, 7), DateTime(2024, 10, 28));
  _expect(addCalendarDays(DateTime(2024, 10, 28), -7), monday);
  _expect(startOfCalendarWeek(DateTime(2025)), DateTime(2024, 12, 30));

  final leapYearStart = DateTime(2024);
  _expect(calendarDaysBetween(leapYearStart, DateTime(2025)), 366);
  _expect(calendarDaysBetween(DateTime(2100), DateTime(2101)), 365);
  _expect(addCalendarDays(leapYearStart, 59), DateTime(2024, 2, 29));
  _expect(addCalendarDays(leapYearStart, 98), DateTime(2024, 4, 8));
  _expect(calendarDaysBetween(leapYearStart, DateTime(2024, 10)), 274);
  _expect(addCalendarDays(leapYearStart, 365), DateTime(2024, 12, 31));
  print('Civil-date checks passed');
}

void _expect(Object actual, Object expected) {
  if (actual != expected) {
    throw StateError('Expected $expected, got $actual');
  }
}
