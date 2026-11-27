import 'package:mongo_dart/mongo_dart.dart';

import 'package:hospital_api/utils/slot.dart';

/// A doctor's weekly schedule, as read from `doctor_schedules`.
class WeeklySchedule {
  /// False when the doctor has no schedule documents at all.
  final bool configured;

  /// False when a schedule document is not in a format this code understands
  /// (a day name or YYYY-MM-DD date, and a list of times).
  final bool understood;

  /// Sorted, unique "HH:MM" times for each weekday (1 = Monday ... 7 = Sunday).
  final Map<int, List<String>> timesByWeekday;

  const WeeklySchedule({
    required this.configured,
    required this.understood,
    required this.timesByWeekday,
  });

  List<String> timesOn(int weekday) => timesByWeekday[weekday] ?? const [];
}

/// Reads and changes the `doctor_schedules` collection. There is one document
/// per doctor and weekday, and it repeats every week.
class ScheduleService {
  final Db db;

  ScheduleService(this.db);

  /// Turns a list such as ["9:00 AM", "14:30"] into sorted, unique 24-hour
  /// "HH:MM" strings. Returns null if it is empty, too long, or has an entry
  /// that is not a valid time.
  static List<String>? parseTimes(Object? raw) {
    if (raw is! List || raw.isEmpty || raw.length > 96) {
      return null;
    }

    final times = <String>{};

    for (final entry in raw) {
      final time = normalizeTime(entry.toString());

      if (time == null) {
        return null;
      }

      times.add(time);
    }

    return times.toList()..sort();
  }

  int? _weekdayOf(Map<String, dynamic> schedule) {
    return weekdayFromName(schedule['day']?.toString() ?? '') ??
        weekdayFromDate(schedule['date']?.toString() ?? '');
  }

  /// The doctor's whole weekly schedule.
  Future<WeeklySchedule> load(String doctorId) async {
    final documents = await db
        .collection('doctor_schedules')
        .find(where.eq('doctorId', doctorId))
        .toList();

    var understood = true;
    final byDay = <int, Set<String>>{};

    for (final schedule in documents) {
      final weekday = _weekdayOf(schedule);
      final rawTimes = schedule['availableTimes'];

      if (weekday == null || rawTimes is! List) {
        understood = false;
        continue;
      }

      final times = byDay.putIfAbsent(weekday, () => <String>{});

      for (final rawTime in rawTimes) {
        final time = normalizeTime(rawTime.toString());

        if (time == null) {
          understood = false;
          continue;
        }

        times.add(time);
      }
    }

    return WeeklySchedule(
      configured: documents.isNotEmpty,
      understood: understood,
      timesByWeekday: {
        for (final entry in byDay.entries) entry.key: (entry.value.toList()..sort()),
      },
    );
  }

  /// The schedule documents of a doctor that fall on [weekday].
  Future<List<Map<String, dynamic>>> documentsOnWeekday(
    String doctorId,
    int weekday,
  ) async {
    final all = await db
        .collection('doctor_schedules')
        .find(where.eq('doctorId', doctorId))
        .toList();

    return all.where((schedule) => _weekdayOf(schedule) == weekday).toList();
  }

  /// Creates the schedule for one weekday, or replaces it if it exists.
  /// Duplicate documents for the same weekday are removed, so the times
  /// shown are exactly [times].
  Future<Map<String, dynamic>> saveDay({
    required String doctorId,
    required String doctorName,
    required int weekday,
    required List<String> times,
  }) async {
    final schedules = db.collection('doctor_schedules');
    final dayName = weekdayNames[weekday - 1];
    final existing = await documentsOnWeekday(doctorId, weekday);

    late final ObjectId scheduleId;

    if (existing.isEmpty) {
      scheduleId = ObjectId();

      await schedules.insertOne({
        '_id': scheduleId,
        'doctorId': doctorId,
        'doctorName': doctorName,
        'day': dayName,
        'availableTimes': times,
      });
    } else {
      scheduleId = existing.first['_id'] as ObjectId;

      await schedules.updateOne(
        where.eq('_id', scheduleId),
        modify
            .set('doctorName', doctorName)
            .set('day', dayName)
            .set('availableTimes', times),
      );

      for (final duplicate in existing.skip(1)) {
        await schedules.deleteOne(where.eq('_id', duplicate['_id']));
      }
    }

    return {
      'id': scheduleId.oid,
      'doctorId': doctorId,
      'doctorName': doctorName,
      'day': dayName,
      'availableTimes': times,
    };
  }

  /// Removes the schedule of one weekday. Returns how many documents went.
  Future<int> deleteDay(String doctorId, int weekday) async {
    final schedules = db.collection('doctor_schedules');
    final existing = await documentsOnWeekday(doctorId, weekday);

    for (final schedule in existing) {
      await schedules.deleteOne(where.eq('_id', schedule['_id']));
    }

    return existing.length;
  }
}
