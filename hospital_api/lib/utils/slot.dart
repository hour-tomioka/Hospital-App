/// Clinic local time is Cambodia time (UTC+7, no daylight saving).
const Duration clinicUtcOffset = Duration(hours: 7);

const List<String> weekdayNames = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

String _two(int value) => value.toString().padLeft(2, '0');

/// Returns 1 (Monday) to 7 (Sunday) for a day name such as "Tuesday" or
/// "tue", or null if it is not a day name.
int? weekdayFromName(String input) {
  final text = input.trim().toLowerCase();

  if (text.length < 3) {
    return null;
  }

  for (var i = 0; i < weekdayNames.length; i++) {
    final name = weekdayNames[i].toLowerCase();

    if (text == name || text == name.substring(0, 3)) {
      return i + 1;
    }
  }

  return null;
}

/// Returns 1 (Monday) to 7 (Sunday) for a YYYY-MM-DD date, or null.
int? weekdayFromDate(String input) {
  final date = normalizeDate(input);

  if (date == null) {
    return null;
  }

  final parts = date.split('-').map(int.parse).toList();

  return DateTime.utc(parts[0], parts[1], parts[2]).weekday;
}

/// Returns the date as YYYY-MM-DD, or null if it is not a real date in that
/// format.
String? normalizeDate(String input) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(input.trim());

  if (match == null) {
    return null;
  }

  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);

  // Rejects impossible dates such as 2026-02-30.
  final parsed = DateTime.utc(year, month, day);

  if (parsed.year != year || parsed.month != month || parsed.day != day) {
    return null;
  }

  return '$year-${_two(month)}-${_two(day)}';
}

/// Returns the time as 24-hour HH:MM, or null if it cannot be understood.
/// Accepts "09:00", "9:00", "09:00:00", "9:00 AM" and "2:30 pm".
String? normalizeTime(String input) {
  final match = RegExp(
    r'^(\d{1,2}):(\d{2})(?::\d{2})?\s*([AaPp][Mm])?$',
  ).firstMatch(input.trim());

  if (match == null) {
    return null;
  }

  var hour = int.parse(match.group(1)!);
  final minute = int.parse(match.group(2)!);
  final meridiem = match.group(3)?.toLowerCase();

  if (minute > 59) {
    return null;
  }

  if (meridiem != null) {
    if (hour < 1 || hour > 12) {
      return null;
    }

    if (meridiem == 'pm' && hour != 12) {
      hour += 12;
    }

    if (meridiem == 'am' && hour == 12) {
      hour = 0;
    }
  } else if (hour > 23) {
    return null;
  }

  return '${_two(hour)}:${_two(minute)}';
}

/// One bookable moment: a date and a time, in clinic local time.
class Slot {
  /// YYYY-MM-DD
  final String date;

  /// 24-hour HH:MM
  final String time;

  /// The same moment in UTC, for comparing with the current time.
  final DateTime startsAtUtc;

  /// 1 (Monday) to 7 (Sunday).
  final int weekday;

  const Slot._(this.date, this.time, this.startsAtUtc, this.weekday);

  String get weekdayName => weekdayNames[weekday - 1];

  /// Returns null if the date or the time is not valid.
  static Slot? tryParse(String date, String time) {
    final normalizedDate = normalizeDate(date);
    final normalizedTime = normalizeTime(time);

    if (normalizedDate == null || normalizedTime == null) {
      return null;
    }

    final dateParts = normalizedDate.split('-').map(int.parse).toList();
    final timeParts = normalizedTime.split(':').map(int.parse).toList();

    final localStart = DateTime.utc(
      dateParts[0],
      dateParts[1],
      dateParts[2],
      timeParts[0],
      timeParts[1],
    );

    return Slot._(
      normalizedDate,
      normalizedTime,
      localStart.subtract(clinicUtcOffset),
      localStart.weekday,
    );
  }

  bool get isInPast => !startsAtUtc.isAfter(DateTime.now().toUtc());

  /// Unique per doctor, date and time. Stored on active appointments so the
  /// database itself refuses a second booking of the same slot.
  String keyFor(String doctorId) => '$doctorId|$date|$time';
}
