import 'dart:convert';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';
import 'package:hospital_api/services/notification_service.dart';
import 'package:hospital_api/services/schedule_service.dart';
import 'package:hospital_api/utils/slot.dart';

/// What a logged-in doctor can do (/api/doctor/...). A doctor only ever sees
/// the appointments of their own doctor record, taken from the account, never
/// from the request.
class DoctorPortalController {
  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-fA-F]{24}$');

  static const Set<String> _statuses = {
    'pending_payment',
    'confirmed',
    'completed',
    'cancelled',
    'expired',
  };

  final Db db;

  DoctorPortalController(this.db);

  late final NotificationService _notify = NotificationService(db);

  late final ScheduleService _schedules = ScheduleService(db);

  /// GET /api/doctor/appointments?date=YYYY-MM-DD&status=confirmed
  ///
  /// `status` defaults to `confirmed` (paid, still to be seen). Use
  /// `status=all` for everything. `date` is optional.
  Future<Response> myAppointments(Request request) async {
    final denied = denyUnlessDoctor(request);

    if (denied != null) {
      return denied;
    }

    try {
      final doctorId = authUserOf(request)!.doctorId!;
      final query = request.url.queryParameters;

      final status = query['status'] ?? 'confirmed';

      if (status != 'all' && !_statuses.contains(status)) {
        return jsonResponse(400, {
          'message': 'status must be all or one of: ${_statuses.join(', ')}.',
        });
      }

      var selector = where.eq('doctorId', doctorId);

      if (status != 'all') {
        selector = selector.eq('status', status);
      }

      final rawDate = query['date'];

      if (rawDate != null) {
        final date = normalizeDate(rawDate);

        if (date == null) {
          return jsonResponse(400, {'message': 'date must be YYYY-MM-DD.'});
        }

        selector = selector.eq('date', date);
      }

      final appointments = await db
          .collection('appointments')
          .find(selector)
          .toList();

      appointments.sort((a, b) {
        final byDate = '${a['date']}'.compareTo('${b['date']}');

        return byDate != 0 ? byDate : '${a['time']}'.compareTo('${b['time']}');
      });

      // Patient names, loaded in one query.
      final patientIds = appointments
          .map((a) => a['patientId']?.toString() ?? '')
          .where(_objectIdPattern.hasMatch)
          .toSet()
          .map(ObjectId.fromHexString)
          .toList();

      final patients = <String, Map<String, dynamic>>{};

      if (patientIds.isNotEmpty) {
        final found = await db
            .collection('users')
            .find(where.oneFrom('_id', patientIds))
            .toList();

        for (final patient in found) {
          patients[(patient['_id'] as ObjectId).oid] = patient;
        }
      }

      final result = appointments.map((appointment) {
        final patient = patients[appointment['patientId']?.toString()];

        return {
          'id': (appointment['_id'] as ObjectId).oid,
          'date': appointment['date'],
          'time': appointment['time'],
          'reason': appointment['reason'],
          'status': appointment['status'],
          'patient': {
            'id': appointment['patientId'],
            'fullName': patient?['fullName'],
            'phone': patient?['phone'],
          },
        };
      }).toList();

      return Response.ok(
        jsonEncode(result),
        headers: {'content-type': 'application/json'},
      );
    } catch (e) {
      print('Doctor appointments error: $e');

      return jsonResponse(500, {'message': 'Failed to load appointments.'});
    }
  }

  /// PATCH `/api/doctor/appointments/<id>/complete`
  ///
  /// Marks one of the doctor's own paid appointments as done.
  Future<Response> completeAppointment(Request request, String id) async {
    final denied = denyUnlessDoctor(request);

    if (denied != null) {
      return denied;
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid appointment ID.'});
      }

      final doctorId = authUserOf(request)!.doctorId!;
      final appointments = db.collection('appointments');
      final appointmentId = ObjectId.fromHexString(id);

      final appointment = await appointments.findOne(
        where.eq('_id', appointmentId),
      );

      // Someone else's appointment looks the same as one that does not exist.
      if (appointment == null || appointment['doctorId'] != doctorId) {
        return jsonResponse(404, {'message': 'Appointment not found.'});
      }

      if (appointment['status'] != 'confirmed') {
        return jsonResponse(409, {
          'message':
              'Only paid (confirmed) appointments can be completed. '
              'This one is ${appointment['status']}.',
        });
      }

      // The status filter makes this safe if two requests arrive together.
      final update = await appointments.updateOne(
        where
            .eq('_id', appointmentId)
            .eq('doctorId', doctorId)
            .eq('status', 'confirmed'),
        modify
            .set('status', 'completed')
            .set('completedAt', DateTime.now().toUtc().toIso8601String()),
      );

      if (update.nMatched == 0) {
        return jsonResponse(409, {
          'message': 'This appointment was just changed. Reload and try again.',
        });
      }

      await _notify.toPatient(
        appointment,
        type: 'appointment_completed',
        title: 'Visit completed',
        message: 'Your visit with ${_notify.describe(appointment)} is '
            'complete. You can now leave a review.',
      );

      return jsonResponse(200, {
        'message': 'Appointment marked as completed.',
        'appointment': {'id': id, 'status': 'completed'},
      });
    } catch (e) {
      print('Complete appointment error: $e');

      return jsonResponse(500, {'message': 'Failed to update the appointment.'});
    }
  }
  // ---------------------------------------------------------------------------
  // The doctor's own weekly schedule
  // ---------------------------------------------------------------------------

  /// Upcoming appointments (waiting for payment, or paid) that fall on
  /// [weekday] at a time that is not in [keepTimes]. These are the bookings
  /// that a schedule change would strand.
  Future<List<Map<String, dynamic>>> _affectedAppointments(
    String doctorId,
    int weekday,
    Set<String> keepTimes,
  ) async {
    final active = await db
        .collection('appointments')
        .find(
          where
              .eq('doctorId', doctorId)
              .oneFrom('status', ['pending_payment', 'confirmed']),
        )
        .toList();

    final affected = <Map<String, dynamic>>[];

    for (final appointment in active) {
      final slot = Slot.tryParse(
        '${appointment['date']}',
        '${appointment['time']}',
      );

      if (slot == null ||
          slot.isInPast ||
          slot.weekday != weekday ||
          keepTimes.contains(slot.time)) {
        continue;
      }

      affected.add({
        'id': (appointment['_id'] as ObjectId).oid,
        'date': slot.date,
        'time': slot.time,
        'status': appointment['status'],
      });
    }

    affected.sort((a, b) {
      final byDate = '${a['date']}'.compareTo('${b['date']}');

      return byDate != 0 ? byDate : '${a['time']}'.compareTo('${b['time']}');
    });

    return affected;
  }

  Response _blocked(String what, List<Map<String, dynamic>> affected) {
    return jsonResponse(409, {
      'message':
          '$what would leave ${affected.length} upcoming appointment(s) '
          'without a time slot. Nothing was changed. Ask the admin to '
          'cancel or move them first.',
      'appointments': affected,
    });
  }

  /// GET /api/doctor/schedule
  Future<Response> mySchedule(Request request) async {
    final denied = denyUnlessDoctor(request);

    if (denied != null) {
      return denied;
    }

    try {
      final doctorId = authUserOf(request)!.doctorId!;
      final schedule = await _schedules.load(doctorId);
      final days = schedule.timesByWeekday.keys.toList()..sort();

      return jsonResponse(200, {
        'doctorId': doctorId,
        'days': [
          for (final day in days)
            {
              'day': weekdayNames[day - 1],
              'availableTimes': schedule.timesByWeekday[day],
            },
        ],
      });
    } catch (e) {
      print('Doctor schedule error: $e');

      return jsonResponse(500, {'message': 'Failed to load your schedule.'});
    }
  }

  /// PUT `/api/doctor/schedule/<day>`  { "availableTimes": ["09:00", "10:00"] }
  ///
  /// Creates or replaces the doctor's own schedule for one weekday. Refused
  /// while it would strand an upcoming appointment.
  Future<Response> setMySchedule(Request request, String day) async {
    final denied = denyUnlessDoctor(request);

    if (denied != null) {
      return denied;
    }

    try {
      final doctorId = authUserOf(request)!.doctorId!;
      final weekday = weekdayFromName(day);

      if (weekday == null) {
        return jsonResponse(400, {
          'message': 'The day must be a weekday name such as Tuesday.',
        });
      }

      Object? decoded;

      try {
        decoded = jsonDecode(await request.readAsString());
      } on FormatException {
        decoded = null;
      }

      final times = ScheduleService.parseTimes(
        decoded is Map ? decoded['availableTimes'] : null,
      );

      if (times == null) {
        return jsonResponse(400, {
          'message':
              'availableTimes must be a non-empty list of times such as '
              '"09:00" or "2:30 PM".',
        });
      }

      if (!_objectIdPattern.hasMatch(doctorId)) {
        return jsonResponse(404, {'message': 'Doctor not found.'});
      }

      final doctor = await db.collection('doctors').findOne(
        where.eq('_id', ObjectId.fromHexString(doctorId)),
      );

      if (doctor == null) {
        return jsonResponse(404, {'message': 'Doctor not found.'});
      }

      final affected = await _affectedAppointments(
        doctorId,
        weekday,
        times.toSet(),
      );

      if (affected.isNotEmpty) {
        return _blocked('This change', affected);
      }

      final saved = await _schedules.saveDay(
        doctorId: doctorId,
        doctorName: '${doctor['name']}',
        weekday: weekday,
        times: times,
      );

      return jsonResponse(200, {
        'message': 'Schedule saved.',
        'schedule': saved,
      });
    } catch (e) {
      print('Set doctor schedule error: $e');

      return jsonResponse(500, {'message': 'Failed to save your schedule.'});
    }
  }

  /// DELETE `/api/doctor/schedule/<day>`
  ///
  /// Removes one working day. Refused while it would strand an upcoming
  /// appointment, and a doctor cannot remove their last working day (with no
  /// schedule at all, any time could be booked).
  Future<Response> deleteMySchedule(Request request, String day) async {
    final denied = denyUnlessDoctor(request);

    if (denied != null) {
      return denied;
    }

    try {
      final doctorId = authUserOf(request)!.doctorId!;
      final weekday = weekdayFromName(day);

      if (weekday == null) {
        return jsonResponse(400, {
          'message': 'The day must be a weekday name such as Tuesday.',
        });
      }

      final schedule = await _schedules.load(doctorId);

      if (!schedule.timesByWeekday.containsKey(weekday)) {
        return jsonResponse(404, {'message': 'You have no schedule that day.'});
      }

      if (schedule.timesByWeekday.length <= 1) {
        return jsonResponse(409, {
          'message':
              'This is your last working day. To stop taking appointments, '
              'ask the admin to turn you off instead.',
        });
      }

      final affected = await _affectedAppointments(doctorId, weekday, {});

      if (affected.isNotEmpty) {
        return _blocked('Removing this day', affected);
      }

      await _schedules.deleteDay(doctorId, weekday);

      return jsonResponse(200, {
        'message': 'Working day removed.',
        'remainingDays': schedule.timesByWeekday.length - 1,
      });
    } catch (e) {
      print('Delete doctor schedule error: $e');

      return jsonResponse(500, {'message': 'Failed to remove the day.'});
    }
  }
}
