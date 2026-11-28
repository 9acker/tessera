/// Small, locale-independent date helpers. Proper localisation comes later.
library;

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];

String two(int n) => n.toString().padLeft(2, '0');

/// `14:05`
String clockTime(DateTime t) => '${two(t.hour)}:${two(t.minute)}';

bool sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Chat-list style: time today, weekday this week, else a short date.
String shortStamp(DateTime t, {DateTime? now}) {
  now ??= DateTime.now();
  if (sameDay(t, now)) return clockTime(t);
  if (now.difference(t).inDays < 7) {
    return _weekdays[t.weekday - 1].substring(0, 3);
  }
  return '${t.day}.${t.month}.${t.year % 100}';
}

/// Day divider label: Today, Yesterday, a weekday, or a full date.
String dayLabel(DateTime t, {DateTime? now}) {
  now ??= DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  final days = today.difference(day).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days < 7 && days > 0) return _weekdays[t.weekday - 1];
  final year = t.year == now.year ? '' : ' ${t.year}';
  return '${t.day} ${_months[t.month - 1]}$year';
}
