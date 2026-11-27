
import 'dart:convert';
import 'dart:io';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';
import 'package:hospital_api/services/schedule_service.dart';
import 'package:hospital_api/utils/fee.dart';
import 'package:hospital_api/utils/slot.dart';

class DoctorController {
  final Db db;

  /// Fee for doctors without their own `feeUsd`, in US dollars.
  final double defaultFeeUsd;

  DoctorController(this.db, {this.defaultFeeUsd = 0.25});

  late final ScheduleService _schedules = ScheduleService(db);

  // GET: Get all doctors
  Future<Response> getAllDoctors(Request request) async {
    final doctors = await db.collection('doctors').find().toList();

    final result = doctors.map((doctor) {
      return {
        'id': doctor['_id'].toString(),
        'name': doctor['name'],
        'specialty': doctor['specialty'],
        'hospital': doctor['hospital'],
        'rating': doctor['rating'],
        'reviewCount': doctor['reviewCount'],
        'experience': doctor['experience'],
        'languages': doctor['languages'],
        'available': doctor['available'],
        'feeUsd': feeForDoctor(doctor, defaultFeeUsd),
        'currency': 'USD',
      };
    }).toList();

    return Response.ok(
      jsonEncode(result),
      headers: {
        HttpHeaders.contentTypeHeader: 'application/json',
      },
    );
  }

  // GET: Get doctor by ID
  Future<Response> getDoctorById(
    Request request,
    String id,
  ) async {
    try {
      final doctorId = ObjectId.fromHexString(id);

      final doctor = await db.collection('doctors').findOne(
        where.eq('_id', doctorId),
      );

      if (doctor == null) {
        return Response.notFound(
          jsonEncode({'message': 'Doctor not found'}),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final result = {
        'id': doctor['_id'].toString(),
        'name': doctor['name'],
        'specialty': doctor['specialty'],
        'hospital': doctor['hospital'],
        'rating': doctor['rating'],
        'reviewCount': doctor['reviewCount'],
        'experience': doctor['experience'],
        'languages': doctor['languages'],
        'available': doctor['available'],
        'feeUsd': feeForDoctor(doctor, defaultFeeUsd),
        'currency': 'USD',
      };

      return Response.ok(
        jsonEncode(result),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    } catch (e) {
      return Response.badRequest(
        body: jsonEncode({'message': 'Invalid doctor ID'}),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    }
  }

  // GET: Get doctor schedule
  Future<Response> getDoctorSchedule(
    Request request,
    String id,
  ) async {
    final schedules = await db
        .collection('doctor_schedules')
        .find(where.eq('doctorId', id))
        .toList();

    final result = schedules.map((schedule) {
      return {
        'id': schedule['_id'].toString(),
        'doctorId': schedule['doctorId'],
        'doctorName': schedule['doctorName'],
        'date': schedule['date'],
        'day': schedule['day'],
        'availableTimes': schedule['availableTimes'],
      };
    }).toList();

    return Response.ok(
      jsonEncode(result),
      headers: {
        HttpHeaders.contentTypeHeader: 'application/json',
      },
    );
  }
  // GET: Times still open for a doctor on one date
  //   /api/doctors/<id>/slots?date=YYYY-MM-DD
  //
  // `slots` lists every time in the doctor's schedule for that weekday and
  // whether it can still be booked. `availableTimes` is just the open ones.
  Future<Response> getAvailableSlots(Request request, String id) async {
    try {
      if (!RegExp(r'^[0-9a-fA-F]{24}$').hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid doctor ID'});
      }

      final rawDate = request.url.queryParameters['date'];
      final date = rawDate == null ? null : normalizeDate(rawDate);

      if (date == null) {
        return jsonResponse(400, {
          'message': 'Send the date as ?date=YYYY-MM-DD.',
        });
      }

      final doctor = await db.collection('doctors').findOne(
        where.eq('_id', ObjectId.fromHexString(id)),
      );

      if (doctor == null) {
        return jsonResponse(404, {'message': 'Doctor not found'});
      }

      final weekday = weekdayFromDate(date)!;

      final answer = <String, dynamic>{
        'doctorId': id,
        'date': date,
        'weekday': weekdayNames[weekday - 1],
        'slots': <Map<String, dynamic>>[],
        'availableTimes': <String>[],
      };

      if (doctor['available'] == false) {
        answer['message'] = 'This doctor is not accepting appointments right now.';

        return jsonResponse(200, answer);
      }

      final schedule = await _schedules.load(id);

      if (!schedule.configured || !schedule.understood) {
        answer['message'] = 'This doctor has no readable weekly schedule yet.';

        return jsonResponse(200, answer);
      }

      final times = schedule.timesOn(weekday);

      if (times.isEmpty) {
        answer['message'] = 'The doctor does not work on ${weekdayNames[weekday - 1]}s.';

        return jsonResponse(200, answer);
      }

      // A completed appointment still holds its time, like a paid one.
      final held = await db
          .collection('appointments')
          .find(
            where
                .eq('doctorId', id)
                .eq('date', date)
                .oneFrom('status', ['pending_payment', 'confirmed', 'completed']),
          )
          .toList();

      final taken = {
        for (final appointment in held)
          normalizeTime('${appointment['time']}') ?? '${appointment['time']}',
      };

      final slots = <Map<String, dynamic>>[];
      final open = <String>[];

      for (final time in times) {
        final slot = Slot.tryParse(date, time);
        final isOpen = !taken.contains(time) && slot != null && !slot.isInPast;

        slots.add({'time': time, 'available': isOpen});

        if (isOpen) {
          open.add(time);
        }
      }

      answer['slots'] = slots;
      answer['availableTimes'] = open;

      return jsonResponse(200, answer);
    } catch (e) {
      print('Get available slots error: $e');

      return jsonResponse(500, {'message': 'Failed to load the time slots.'});
    }
  }
}
