
// import 'dart:convert';
// import 'dart:io';

// import 'package:mongo_dart/mongo_dart.dart';
// import 'package:shelf/shelf.dart';

// class AppointmentController {
//   final Db db;

//   AppointmentController(this.db);

//   // POST: Create an appointment
//   Future<Response> createAppointment(Request request) async {
//     try {
//       final body = await request.readAsString();
//       final data = jsonDecode(body) as Map<String, dynamic>;

//       final patientId = data['patientId']?.toString();
//       final doctorId = data['doctorId']?.toString();
//       final date = data['date']?.toString();
//       final time = data['time']?.toString();

//       if (patientId == null ||
//           patientId.isEmpty ||
//           doctorId == null ||
//           doctorId.isEmpty ||
//           date == null ||
//           date.isEmpty ||
//           time == null ||
//           time.isEmpty) {
//         return Response(
//           400,
//           body: jsonEncode({
//             'message': 'patientId, doctorId, date, and time are required.',
//           }),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       // Check that the patient exists.
//       if (!RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(patientId)) {
//         return Response.badRequest(
//           body: jsonEncode({'message': 'Invalid patient ID.'}),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       final patient = await db.collection('users').findOne(
//         where.eq('_id', ObjectId.fromHexString(patientId)),
//       );

//       if (patient == null || patient['role'] != 'patient') {
//         return Response.notFound(
//           jsonEncode({'message': 'Patient not found.'}),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       // Check that the doctor exists.
//       final doctor = await db.collection('doctors').findOne(
//         where.eq('_id', ObjectId.fromHexString(doctorId)),
//       );

//       if (doctor == null) {
//         return Response(
//           404,
//           body: jsonEncode({'message': 'Doctor not found.'}),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       final appointment = {
//         'patientId': patientId,
//         'doctorId': doctorId,
//         'doctorName': doctor['name'],
//         'hospital': doctor['hospital'],
//         'date': date,
//         'time': time,
//         'reason': data['reason']?.toString() ?? 'General Checkup',
//         'status': 'pending_payment',
//         'createdAt': DateTime.now().toUtc().toIso8601String(),
//       };

//       final result = await db
//           .collection('appointments')
//           .insertOne(appointment);

//       final transactionId =
//           'APT${DateTime.now().microsecondsSinceEpoch}';

//       final payment = {
//       'appointmentId': result.id,
//       'patientId': patientId,
//       'transactionId': transactionId,
//       'amount': 1000,
//       'currency': 'KHR',
//       'paymentMethod': 'ABA PayWay',
//       'status': 'pending',
//       'createdAt': DateTime.now().toUtc().toIso8601String(),
//     };

//       await db.collection('payments').insertOne(payment);

//       return Response(
//         201,
//         body: jsonEncode({
//           'message': 'Appointment booked successfully.',
//           'appointment': {
//             ...appointment,
//             'id': result.id is ObjectId
//                 ? (result.id as ObjectId).oid
//                 : result.id.toString(),
//           },
//         }),
//         headers: {
//           HttpHeaders.contentTypeHeader: 'application/json',
//         },
//       );
//     } on FormatException {
//       return Response(
//         400,
//         body: jsonEncode({
//           'message': 'Invalid JSON or ID format.',
//         }),
//         headers: {
//           HttpHeaders.contentTypeHeader: 'application/json',
//         },
//       );
//     } catch (e) {
//       print('Create appointment error: $e');

//       return Response(
//         500,
//         body: jsonEncode({
//           'message': 'Failed to book appointment.',
//         }),
//         headers: {
//           HttpHeaders.contentTypeHeader: 'application/json',
//         },
//       );
//     }
//   }

//   // PATCH: Reschedule an appointment
//   Future<Response> rescheduleAppointment(
//     Request request,
//     String id,
//   ) async {
//     try {
//       if (!RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(id)) {
//         return Response.badRequest(
//           body: jsonEncode({'message': 'Invalid appointment ID.'}),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       final appointmentId = ObjectId.fromHexString(id);

//       final body = await request.readAsString();
//       final data = jsonDecode(body) as Map<String, dynamic>;

//       final date = data['date']?.toString();
//       final time = data['time']?.toString();

//       if (date == null ||
//           date.isEmpty ||
//           time == null ||
//           time.isEmpty) {
//         return Response(
//           400,
//           body: jsonEncode({
//             'message': 'Date and time are required.',
//           }),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       final appointments = db.collection('appointments');

//       final appointment = await appointments.findOne(
//         where.eq('_id', appointmentId),
//       );

//       if (appointment == null) {
//         return Response.notFound(
//           jsonEncode({'message': 'Appointment not found.'}),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       if (appointment['status'] == 'cancelled') {
//         return Response(
//           409,
//           body: jsonEncode({
//             'message': 'Cancelled appointments cannot be rescheduled.',
//           }),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       if (appointment['status'] == 'pending_payment') {
//         return Response(
//           409,
//           body: jsonEncode({
//             'message': 'Please complete payment before rescheduling.',
//           }),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       await appointments.updateOne(
//         where.eq('_id', appointmentId),
//         modify
//             .set('date', date)
//             .set('time', time)
//             .set('status', 'confirmed')
//             .set('updatedAt', DateTime.now().toUtc().toIso8601String()),
//       );

//       return Response.ok(
//         jsonEncode({
//           'message': 'Appointment rescheduled successfully.',
//           'appointment': {
//             'id': id,
//             'patientId': appointment['patientId'],
//             'doctorId': appointment['doctorId'],
//             'doctorName': appointment['doctorName'],
//             'hospital': appointment['hospital'],
//             'date': date,
//             'time': time,
//             'reason': appointment['reason'],
//             'status': 'confirmed',
//           },
//         }),
//         headers: {
//           HttpHeaders.contentTypeHeader: 'application/json',
//         },
//       );
//     } on FormatException {
//       return Response.badRequest(
//         body: jsonEncode({
//           'message': 'Invalid JSON or appointment ID.',
//         }),
//         headers: {
//           HttpHeaders.contentTypeHeader: 'application/json',
//         },
//       );
//     } catch (e) {
//       print('Reschedule appointment error: $e');

//       return Response(
//         500,
//         body: jsonEncode({
//           'message': 'Failed to reschedule appointment.',
//         }),
//         headers: {
//           HttpHeaders.contentTypeHeader: 'application/json',
//         },
//       );
//     }
//   }

//   // PATCH: Cancel an appointment
//   Future<Response> cancelAppointment(
//     Request request,
//     String id,
//   ) async {
//     try {
//       if (!RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(id)) {
//         return Response.badRequest(
//           body: jsonEncode({
//             'message': 'Invalid appointment ID.',
//           }),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       final appointments = db.collection('appointments');
//       final appointmentId = ObjectId.fromHexString(id);

//       final appointment = await appointments.findOne(
//         where.eq('_id', appointmentId),
//       );

//       if (appointment == null) {
//         return Response.notFound(
//           jsonEncode({
//             'message': 'Appointment not found.',
//           }),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       if (appointment['status'] == 'cancelled') {
//         return Response(
//           409,
//           body: jsonEncode({
//             'message': 'Appointment is already cancelled.',
//           }),
//           headers: {
//             HttpHeaders.contentTypeHeader: 'application/json',
//           },
//         );
//       }

//       await appointments.updateOne(
//         where.eq('_id', appointmentId),
//         modify
//             .set('status', 'cancelled')
//             .set('updatedAt', DateTime.now().toUtc().toIso8601String()),
//       );

//       return Response.ok(
//         jsonEncode({
//           'message': 'Appointment cancelled successfully.',
//           'appointment': {
//             'id': id,
//             'patientId': appointment['patientId'],
//             'doctorId': appointment['doctorId'],
//             'doctorName': appointment['doctorName'],
//             'hospital': appointment['hospital'],
//             'date': appointment['date'],
//             'time': appointment['time'],
//             'reason': appointment['reason'],
//             'status': 'cancelled',
//           },
//         }),
//         headers: {
//           HttpHeaders.contentTypeHeader: 'application/json',
//         },
//       );
//     } catch (e) {
//       print('Cancel appointment error: $e');

//       return Response(
//         500,
//         body: jsonEncode({
//           'message': 'Failed to cancel appointment.',
//         }),
//         headers: {
//           HttpHeaders.contentTypeHeader: 'application/json',
//         },
//       );
//     }
//   }

//   // GET: Get appointments for a patient
//   Future<Response> getAppointmentsForPatient(
//     Request request,
//     String userId,
//   ) async {
//     final appointments = await db
//         .collection('appointments')
//         .find(where.eq('patientId', userId))
//         .toList();

//     final result = appointments.map((appointment) {
//       return {
//         'id': (appointment['_id'] as ObjectId).oid,
//         'patientId': appointment['patientId'],
//         'doctorId': appointment['doctorId'],
//         'doctorName': appointment['doctorName'],
//         'hospital': appointment['hospital'],
//         'date': appointment['date'],
//         'time': appointment['time'],
//         'reason': appointment['reason'],
//         'status': appointment['status'],
//         'createdAt': appointment['createdAt'],
//       };
//     }).toList();

//     return Response.ok(
//       jsonEncode(result),
//       headers: {
//         HttpHeaders.contentTypeHeader: 'application/json',
//       },
//     );
//   }
// }


import 'dart:convert';
import 'dart:io';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';
import 'package:hospital_api/services/appointment_expiry.dart';
import 'package:hospital_api/services/notification_service.dart';
import 'package:hospital_api/utils/fee.dart';
import 'package:hospital_api/utils/slot.dart';

class AppointmentController {
  final Db db;

  /// Default fee in US dollars, for doctors without their own `feeUsd`.
  final double appointmentFeeUsd;

  /// Frees the slot of appointments that are not paid in time.
  final AppointmentExpiry expiry;

  late final NotificationService _notify = NotificationService(db);

  AppointmentController(
    this.db, {
    this.appointmentFeeUsd = 0.25,
    required this.expiry,
  });

  // An appointment in one of these states is holding its time slot.
  static const List<String> _activeStatuses = ['pending_payment', 'confirmed'];

  static const String _slotFormatMessage =
      'Use date as YYYY-MM-DD and time as HH:MM, '
      'for example 2026-11-20 and 09:00.';

  // The database rejects a second active appointment with the same slotKey.
  bool _isDuplicateKey(Object error) {
    final text = error.toString().toLowerCase();

    return text.contains('e11000') || text.contains('duplicate key');
  }

  /// Checks that a doctor can be booked at this slot.
  /// Returns an error response, or null when the slot is free.
  Future<Response?> _slotProblem({
    required Map<String, dynamic> doctor,
    required String doctorId,
    required Slot slot,
    ObjectId? excludeAppointmentId,
  }) async {
    if (doctor['available'] == false) {
      return jsonResponse(409, {
        'message': 'This doctor is not accepting appointments right now.',
      });
    }

    if (slot.isInPast) {
      return jsonResponse(400, {
        'message': 'The appointment time must be in the future.',
      });
    }

    // The doctor's schedule repeats every week: a "Tuesday" schedule applies
    // to every Tuesday. If the doctor has a schedule, the slot must be on one
    // of its days and at one of its times.
    final schedules = await db
        .collection('doctor_schedules')
        .find(where.eq('doctorId', doctorId))
        .toList();

    if (schedules.isNotEmpty) {
      var understood = true;
      final workingDays = <int>{};
      List<String>? timesForDay;

      for (final schedule in schedules) {
        // Use the "day" name, or work it out from "date" if there is none.
        final scheduleDay =
            weekdayFromName(schedule['day']?.toString() ?? '') ??
            weekdayFromDate(schedule['date']?.toString() ?? '');

        final rawTimes = schedule['availableTimes'];

        if (scheduleDay == null || rawTimes is! List) {
          understood = false;
          break;
        }

        final times = <String>[];

        for (final rawTime in rawTimes) {
          final scheduleTime = normalizeTime(rawTime.toString());

          if (scheduleTime == null) {
            understood = false;
            break;
          }

          times.add(scheduleTime);
        }

        if (!understood) {
          break;
        }

        workingDays.add(scheduleDay);

        if (scheduleDay == slot.weekday) {
          (timesForDay ??= <String>[]).addAll(times);
        }
      }

      if (!understood) {
        // Schedule data in a format this check does not know: do not block.
        print(
          'Warning: schedule for doctor $doctorId is not in the expected '
          'format (day name or YYYY-MM-DD date, availableTimes list). '
          'Skipping the schedule check.',
        );
      } else if (timesForDay == null) {
        final sortedDays = workingDays.toList();
        sortedDays.sort();

        return jsonResponse(409, {
          'message': 'The doctor does not work on ${slot.weekdayName}s.',
          'workingDays': [
            for (final day in sortedDays) weekdayNames[day - 1],
          ],
        });
      } else if (!timesForDay.contains(slot.time)) {
        final availableTimes = timesForDay.toSet().toList();
        availableTimes.sort();

        return jsonResponse(409, {
          'message': 'The doctor is not available at ${slot.time} on '
              '${slot.weekdayName}s.',
          'availableTimes': availableTimes,
        });
      }
    }

    // The slot must not already be held by another active appointment.
    var selector = where
        .eq('doctorId', doctorId)
        .eq('date', slot.date)
        .eq('time', slot.time)
        .oneFrom('status', _activeStatuses);

    if (excludeAppointmentId != null) {
      selector = selector.ne('_id', excludeAppointmentId);
    }

    final taken = await db.collection('appointments').findOne(selector);

    if (taken != null) {
      return jsonResponse(409, {
        'message': 'This time slot is already booked. Choose another time.',
      });
    }

    return null;
  }

  // POST: Create an appointment
  Future<Response> createAppointment(Request request) async {
    try {
      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final user = authUserOf(request);

      if (user == null) {
        return jsonResponse(401, {'message': 'Please log in.'});
      }

      // Patients always book for themselves: the ID comes from the login
      // token, not from the request body. Only an admin may book for others.
      final requestedPatientId = data['patientId']?.toString();

      if (!user.isAdmin &&
          requestedPatientId != null &&
          requestedPatientId.isNotEmpty &&
          requestedPatientId != user.id) {
        return jsonResponse(403, {
          'message': 'You can only book appointments for yourself.',
        });
      }

      final patientId = user.isAdmin ? requestedPatientId : user.id;
      final doctorId = data['doctorId']?.toString();
      final date = data['date']?.toString();
      final time = data['time']?.toString();

      if (patientId == null ||
          patientId.isEmpty ||
          doctorId == null ||
          doctorId.isEmpty ||
          date == null ||
          date.isEmpty ||
          time == null ||
          time.isEmpty) {
        return Response(
          400,
          body: jsonEncode({
            'message': 'doctorId, date, and time are required.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      // Check that the patient exists.
      if (!RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(patientId)) {
        return Response.badRequest(
          body: jsonEncode({'message': 'Invalid patient ID.'}),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final patient = await db.collection('users').findOne(
        where.eq('_id', ObjectId.fromHexString(patientId)),
      );

      if (patient == null || patient['role'] != 'patient') {
        return Response.notFound(
          jsonEncode({'message': 'Patient not found.'}),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      if (!RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(doctorId)) {
        return Response.badRequest(
          body: jsonEncode({'message': 'Invalid doctor ID.'}),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      // Check that the doctor exists.
      final doctor = await db.collection('doctors').findOne(
        where.eq('_id', ObjectId.fromHexString(doctorId)),
      );

      if (doctor == null) {
        return Response(
          404,
          body: jsonEncode({'message': 'Doctor not found.'}),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final slot = Slot.tryParse(date, time);

      if (slot == null) {
        return jsonResponse(400, {'message': _slotFormatMessage});
      }

      // An unpaid booking that is past its deadline must not keep blocking
      // this time just because the next sweep has not run yet.
      await expiry.expireOverdue(
        doctorId: doctorId,
        date: slot.date,
        time: slot.time,
      );

      final slotProblem = await _slotProblem(
        doctor: doctor,
        doctorId: doctorId,
        slot: slot,
      );

      if (slotProblem != null) {
        return slotProblem;
      }

      final bookedAt = DateTime.now().toUtc();

      // Each doctor can have their own fee. The amount is copied into the
      // payment now, so a later fee change does not affect this booking.
      final feeUsd = feeForDoctor(doctor, appointmentFeeUsd);

      final appointment = {
        'patientId': patientId,
        'doctorId': doctorId,
        'doctorName': doctor['name'],
        'hospital': doctor['hospital'],
        'date': slot.date,
        'time': slot.time,
        'slotKey': slot.keyFor(doctorId),
        'reason': data['reason']?.toString() ?? 'General Checkup',
        'status': 'pending_payment',
        // The appointment is cancelled automatically if not paid by then.
        'payBy': expiry.payByFrom(bookedAt),
        'createdAt': bookedAt.toIso8601String(),
      };

      final result = await db
          .collection('appointments')
          .insertOne(appointment);

      // Someone else booked the same slot at the same moment.
      if (!result.isSuccess) {
        return jsonResponse(409, {
          'message': 'This time slot was just booked. Choose another time.',
        });
      }

      // The payment is created now and paid later by scanning a KHQR.
      final payment = {
        'appointmentId': result.id,
        'patientId': patientId,
        'amount': feeUsd,
        'currency': 'USD',
        'paymentMethod': 'CutLuy KHQR',
        'status': 'pending',
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      };

      await db.collection('payments').insertOne(payment);

      return Response(
        201,
        body: jsonEncode({
          'message': 'Appointment booked successfully.',
          'payment': {
            'amount': feeUsd,
            'currency': 'USD',
            'status': 'pending',
            'payBy': appointment['payBy'],
          },
          'appointment': {
            for (final entry in appointment.entries)
              if (entry.key != 'slotKey') entry.key: entry.value,
            'id': result.id is ObjectId
                ? (result.id as ObjectId).oid
                : result.id.toString(),
          },
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    } on FormatException {
      return Response(
        400,
        body: jsonEncode({
          'message': 'Invalid JSON or ID format.',
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    } catch (e) {
      if (_isDuplicateKey(e)) {
        return jsonResponse(409, {
          'message': 'This time slot was just booked. Choose another time.',
        });
      }

      print('Create appointment error: $e');

      return Response(
        500,
        body: jsonEncode({
          'message': 'Failed to book appointment.',
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    }
  }

  // PATCH: Reschedule an appointment
  Future<Response> rescheduleAppointment(
    Request request,
    String id,
  ) async {
    try {
      if (!RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(id)) {
        return Response.badRequest(
          body: jsonEncode({'message': 'Invalid appointment ID.'}),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final appointmentId = ObjectId.fromHexString(id);

      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final date = data['date']?.toString();
      final time = data['time']?.toString();

      if (date == null ||
          date.isEmpty ||
          time == null ||
          time.isEmpty) {
        return Response(
          400,
          body: jsonEncode({
            'message': 'Date and time are required.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final appointments = db.collection('appointments');

      final appointment = await appointments.findOne(
        where.eq('_id', appointmentId),
      );

      if (appointment == null) {
        return Response.notFound(
          jsonEncode({'message': 'Appointment not found.'}),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      // Only the patient who owns this appointment (or an admin) may change it.
      final denied = denyUnlessOwner(request, appointment['patientId']);

      if (denied != null) {
        return denied;
      }

      if (appointment['status'] == 'cancelled') {
        return Response(
          409,
          body: jsonEncode({
            'message': 'Cancelled appointments cannot be rescheduled.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      if (appointment['status'] == 'completed') {
        return jsonResponse(409, {
          'message': 'Completed appointments cannot be rescheduled.',
        });
      }

      if (appointment['status'] == 'expired') {
        return jsonResponse(409, {
          'message': 'This appointment expired because it was not paid. '
              'Book a new one.',
        });
      }

      if (appointment['status'] == 'pending_payment') {
        return Response(
          409,
          body: jsonEncode({
            'message': 'Please complete payment before rescheduling.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final slot = Slot.tryParse(date, time);

      if (slot == null) {
        return jsonResponse(400, {'message': _slotFormatMessage});
      }

      final doctorId = appointment['doctorId']?.toString() ?? '';

      final doctor = RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(doctorId)
          ? await db.collection('doctors').findOne(
              where.eq('_id', ObjectId.fromHexString(doctorId)),
            )
          : null;

      if (doctor == null) {
        return jsonResponse(404, {'message': 'Doctor not found.'});
      }

      // The new slot must be free (this appointment itself does not count).
      final slotProblem = await _slotProblem(
        doctor: doctor,
        doctorId: doctorId,
        slot: slot,
        excludeAppointmentId: appointmentId,
      );

      if (slotProblem != null) {
        return slotProblem;
      }

      final updated = await appointments.updateOne(
        where.eq('_id', appointmentId),
        modify
            .set('date', slot.date)
            .set('time', slot.time)
            .set('slotKey', slot.keyFor(doctorId))
            .set('status', 'confirmed')
            .set('updatedAt', DateTime.now().toUtc().toIso8601String()),
      );

      // Someone else booked the same slot at the same moment.
      if (!updated.isSuccess) {
        return jsonResponse(409, {
          'message': 'This time slot was just booked. Choose another time.',
        });
      }

      final moved = {...appointment, 'date': slot.date, 'time': slot.time};

      await _notify.toPatient(
        moved,
        type: 'appointment_rescheduled',
        title: 'Appointment rescheduled',
        message: 'Your appointment is now with ${_notify.describe(moved)}.',
      );

      await _notify.toDoctor(
        moved,
        type: 'appointment_rescheduled',
        title: 'Appointment moved',
        message: 'An appointment on ${appointment['date']} at '
            '${appointment['time']} moved to ${slot.date} at ${slot.time}.',
      );

      return Response.ok(
        jsonEncode({
          'message': 'Appointment rescheduled successfully.',
          'appointment': {
            'id': id,
            'patientId': appointment['patientId'],
            'doctorId': appointment['doctorId'],
            'doctorName': appointment['doctorName'],
            'hospital': appointment['hospital'],
            'date': slot.date,
            'time': slot.time,
            'reason': appointment['reason'],
            'status': 'confirmed',
          },
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    } on FormatException {
      return Response.badRequest(
        body: jsonEncode({
          'message': 'Invalid JSON or appointment ID.',
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    } catch (e) {
      if (_isDuplicateKey(e)) {
        return jsonResponse(409, {
          'message': 'This time slot was just booked. Choose another time.',
        });
      }

      print('Reschedule appointment error: $e');

      return Response(
        500,
        body: jsonEncode({
          'message': 'Failed to reschedule appointment.',
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    }
  }

  // PATCH: Cancel an appointment
  Future<Response> cancelAppointment(
    Request request,
    String id,
  ) async {
    try {
      if (!RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(id)) {
        return Response.badRequest(
          body: jsonEncode({
            'message': 'Invalid appointment ID.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final appointments = db.collection('appointments');
      final appointmentId = ObjectId.fromHexString(id);

      final appointment = await appointments.findOne(
        where.eq('_id', appointmentId),
      );

      if (appointment == null) {
        return Response.notFound(
          jsonEncode({
            'message': 'Appointment not found.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      // Only the patient who owns this appointment (or an admin) may change it.
      final denied = denyUnlessOwner(request, appointment['patientId']);

      if (denied != null) {
        return denied;
      }

      if (appointment['status'] == 'cancelled') {
        return Response(
          409,
          body: jsonEncode({
            'message': 'Appointment is already cancelled.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      if (appointment['status'] == 'completed') {
        return jsonResponse(409, {
          'message': 'Completed appointments cannot be cancelled.',
        });
      }

      if (appointment['status'] == 'expired') {
        return jsonResponse(409, {
          'message': 'This appointment already expired because it was not '
              'paid.',
        });
      }

      final now = DateTime.now().toUtc().toIso8601String();

      await appointments.updateOne(
        where.eq('_id', appointmentId),
        // Removing slotKey frees the time for someone else.
        modify
            .set('status', 'cancelled')
            .set('updatedAt', now)
            .unset('slotKey'),
      );

      // Keep the payment in step with the appointment.
      final payments = db.collection('payments');
      final payment = await payments.findOne(
        where.eq('appointmentId', appointmentId),
      );

      var refundPending = false;

      if (payment != null) {
        if (payment['status'] == 'pending') {
          // Stop the unpaid payment; a late payment is flagged by the callback.
          await payments.updateOne(
            where.eq('_id', payment['_id']).eq('status', 'pending'),
            modify.set('status', 'cancelled').set('cancelledAt', now),
          );
        } else if (payment['status'] == 'paid') {
          // Money was already received: flag it for a manual refund.
          await payments.updateOne(
            where.eq('_id', payment['_id']),
            modify
                .set('needsRefund', true)
                .set('refundReason', 'Appointment cancelled after payment.')
                .set('refundFlaggedAt', now),
          );
          refundPending = true;
        }
      }

      final cancelledByAdmin = authUserOf(request)?.isAdmin == true;

      await _notify.toPatient(
        appointment,
        type: 'appointment_cancelled',
        title: 'Appointment cancelled',
        message: 'Your appointment with ${_notify.describe(appointment)} was '
            'cancelled${cancelledByAdmin ? ' by the clinic' : ''}.'
            '${refundPending ? ' Your payment will be refunded.' : ''}',
      );

      // The doctor only cares about appointments that were paid.
      if (appointment['status'] == 'confirmed') {
        await _notify.toDoctor(
          appointment,
          type: 'appointment_cancelled',
          title: 'Appointment cancelled',
          message: 'The appointment on ${appointment['date']} at '
              '${appointment['time']} was cancelled.',
        );
      }

      return Response.ok(
        jsonEncode({
          'message': 'Appointment cancelled successfully.',
          'refundPending': refundPending,
          'appointment': {
            'id': id,
            'patientId': appointment['patientId'],
            'doctorId': appointment['doctorId'],
            'doctorName': appointment['doctorName'],
            'hospital': appointment['hospital'],
            'date': appointment['date'],
            'time': appointment['time'],
            'reason': appointment['reason'],
            'status': 'cancelled',
          },
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    } catch (e) {
      print('Cancel appointment error: $e');

      return Response(
        500,
        body: jsonEncode({
          'message': 'Failed to cancel appointment.',
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    }
  }

  // GET: Get appointments for a patient
  Future<Response> getAppointmentsForPatient(
    Request request,
    String userId,
  ) async {
    // "/api/appointments/me" means the logged-in patient.
    final patientId = userId == 'me'
        ? (authUserOf(request)?.id ?? '')
        : userId;

    // A patient may only list their own appointments.
    final denied = denyUnlessOwner(request, patientId);

    if (denied != null) {
      return denied;
    }

    final appointments = await db
        .collection('appointments')
        .find(where.eq('patientId', patientId))
        .toList();

    final result = appointments.map((appointment) {
      return {
        'id': (appointment['_id'] as ObjectId).oid,
        'patientId': appointment['patientId'],
        'doctorId': appointment['doctorId'],
        'doctorName': appointment['doctorName'],
        'hospital': appointment['hospital'],
        'date': appointment['date'],
        'time': appointment['time'],
        'reason': appointment['reason'],
        'status': appointment['status'],
        if (appointment['status'] == 'pending_payment')
          'payBy': appointment['payBy'] ??
              DateTime.tryParse('${appointment['createdAt']}')
                  ?.toUtc()
                  .add(expiry.deadline)
                  .toIso8601String(),
        'createdAt': appointment['createdAt'],
      };
    }).toList();

    return Response.ok(
      jsonEncode(result),
      headers: {
        HttpHeaders.contentTypeHeader: 'application/json',
      },
    );
  }
}

