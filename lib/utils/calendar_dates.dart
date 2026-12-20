final firstCalendarDate = DateTime(1900);
final lastCalendarDate = DateTime(2200, 12, 31);

bool isSupportedCalendarDate(DateTime date) =>
    date.year >= firstCalendarDate.year && date.year <= lastCalendarDate.year;

DateTime clampCalendarDate(DateTime date) {
  if (date.year < firstCalendarDate.year) return firstCalendarDate;
  if (date.year > lastCalendarDate.year) return lastCalendarDate;
  return DateTime(date.year, date.month, date.day);
}

/// Moves between local calendar dates even when a day is shorter or longer.
DateTime addCalendarDays(DateTime date, int days) =>
    DateTime(date.year, date.month, date.day + days);

/// Treats the date components as UTC solely to count Gregorian calendar days.
int calendarDaysBetween(DateTime from, DateTime to) =>
    DateTime.utc(to.year, to.month, to.day)
        .difference(DateTime.utc(from.year, from.month, from.day))
        .inDays;

DateTime startOfCalendarWeek(DateTime date) =>
    addCalendarDays(date, DateTime.monday - date.weekday);
