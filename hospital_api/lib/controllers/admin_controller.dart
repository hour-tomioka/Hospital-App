import 'dart:convert';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';
import 'package:hospital_api/services/auth_service.dart';
import 'package:hospital_api/services/notification_service.dart';
import 'package:hospital_api/services/password_hasher.dart';
import 'package:hospital_api/utils/fee.dart';
import 'package:hospital_api/utils/slot.dart';

/// Everything under /api/admin. Every handler first calls
/// [denyUnlessAdmin], so a patient or doctor token gets 403.
class AdminController {
  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-fA-F]{24}$');
  static final RegExp _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  static const Set<String> _roles = {'patient', 'doctor', 'admin'};

  final Db db;
  final AuthService authService;

  AdminController({required this.db, required this.authService});

  late final NotificationService _notify = NotificationService(db);

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  /// The JSON object in the request body, or null if it is missing or invalid.
  Future<Map<String, dynamic>?> _readBody(Request request) async {
    try {
      final decoded = jsonDecode(await request.readAsString());

      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  Response _badBody() {
    return jsonResponse(400, {'message': 'Send a JSON object as the body.'});
  }

  String? _text(Object? value) {
    final text = value?.toString().trim() ?? '';

    return text.isEmpty ? null : text;
  }

  Map<String, dynamic> _doctorJson(Map<String, dynamic> doctor) {
    return {
      'id': (doctor['_id'] as ObjectId).oid,
      'name': doctor['name'],
      'specialty': doctor['specialty'],
      'hospital': doctor['hospital'],
      'rating': doctor['rating'],
      'reviewCount': doctor['reviewCount'],
      'experience': doctor['experience'],
      'languages': doctor['languages'],
      'available': doctor['available'],
      // null means the doctor is charged the default fee.
      'feeUsd': parseFeeUsd(doctor['feeUsd']),
    };
  }

  Map<String, dynamic> _userJson(Map<String, dynamic> user) {
    // Never include passwordHash.
    return {
      'id': (user['_id'] as ObjectId).oid,
      'fullName': user['fullName'],
      'email': user['email'],
      'phone': user['phone'],
      'role': user['role'],
      'disabled': user['disabled'] == true,
      if (user['doctorId'] != null) 'doctorId': user['doctorId'],
    };
  }

  Future<Map<String, dynamic>?> _findDoctor(String id) {
    return db.collection('doctors').findOne(
      where.eq('_id', ObjectId.fromHexString(id)),
    );
  }

  /// Parses a list of times such as ["9:00 AM", "14:30"] into sorted, unique
  /// 24-hour "HH:MM" strings. Returns null if any entry is not a valid time.
  List<String>? _parseTimes(Object? raw) {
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

  /// The schedule documents of a doctor that fall on [weekday] (1 = Monday).
  /// A schedule has either a `day` name or a `date`; both are understood.
  Future<List<Map<String, dynamic>>> _schedulesOnWeekday(
    String doctorId,
    int weekday,
  ) async {
    final all = await db
        .collection('doctor_schedules')
        .find(where.eq('doctorId', doctorId))
        .toList();

    return all.where((schedule) {
      final day =
          weekdayFromName(schedule['day']?.toString() ?? '') ??
          weekdayFromDate(schedule['date']?.toString() ?? '');

      return day == weekday;
    }).toList();
  }

  /// Creates a login. Returns the new user, or an error [Response].
  Future<Object> _createUser({
    required Map<String, dynamic> data,
    required String role,
    String? doctorId,
    String? defaultFullName,
  }) async {
    final email = _text(data['email'])?.toLowerCase() ?? '';
    final password = data['password']?.toString() ?? '';
    final fullName = _text(data['fullName']) ?? defaultFullName;

    if (fullName == null || email.isEmpty || password.isEmpty) {
      return jsonResponse(400, {
        'message': 'fullName, email and password are required.',
      });
    }

    if (!_emailPattern.hasMatch(email)) {
      return jsonResponse(400, {'message': 'Invalid email address.'});
    }

    if (password.length < 8 || password.length > 128) {
      return jsonResponse(400, {
        'message': 'Password must be 8 to 128 characters long.',
      });
    }

    final users = db.collection('users');

    if (await users.findOne(where.eq('email', email)) != null) {
      return jsonResponse(409, {'message': 'Email is already registered.'});
    }

    final user = <String, dynamic>{
      '_id': ObjectId(),
      'fullName': fullName,
      'email': email,
      'phone': _text(data['phone']) ?? '',
      'passwordHash': await hashPassword(
        password,
        iterations: authService.passwordIterations,
      ),
      'role': role,
      'doctorId': ?doctorId,
      'tokenVersion': 0,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    };

    final inserted = await users.insertOne(user);

    // The unique indexes on email and doctorId refuse a duplicate even if two
    // requests arrive at the same moment.
    if (!inserted.isSuccess) {
      return jsonResponse(409, {
        'message': 'This email or doctor already has an account.',
      });
    }

    return user;
  }

  // ---------------------------------------------------------------------------
  // Doctors
  // ---------------------------------------------------------------------------

  /// POST /api/admin/doctors
  /// { "name", "specialty", "hospital", "feeUsd"?, "experience"?,
  ///   "languages"?, "available"?, "rating"?, "reviewCount"? }
  /// Without feeUsd the doctor is charged the default fee.
  Future<Response> createDoctor(Request request) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      final data = await _readBody(request);

      if (data == null) {
        return _badBody();
      }

      final name = _text(data['name']);
      final specialty = _text(data['specialty']);
      final hospital = _text(data['hospital']);

      if (name == null || specialty == null || hospital == null) {
        return jsonResponse(400, {
          'message': 'name, specialty and hospital are required.',
        });
      }

      final languages = data['languages'];

      if (languages != null &&
          (languages is! List || languages.any((l) => l is! String))) {
        return jsonResponse(400, {
          'message': 'languages must be a list of text, for example ["English"].',
        });
      }

      double? feeUsd;

      if (data['feeUsd'] != null) {
        feeUsd = parseFeeUsd(data['feeUsd']);

        if (feeUsd == null) {
          return jsonResponse(400, {'message': feeRangeMessage});
        }
      }

      final doctor = <String, dynamic>{
        '_id': ObjectId(),
        'name': name,
        'specialty': specialty,
        'hospital': hospital,
        'rating': data['rating'] is num ? data['rating'] : 0,
        'reviewCount': data['reviewCount'] is int ? data['reviewCount'] : 0,
        'experience': data['experience'] ?? '',
        'languages': languages ?? <String>[],
        'available': data['available'] is bool ? data['available'] : true,
        'feeUsd': ?feeUsd,
      };

      final inserted = await db.collection('doctors').insertOne(doctor);

      if (!inserted.isSuccess) {
        return jsonResponse(500, {'message': 'Failed to add the doctor.'});
      }

      return jsonResponse(201, {
        'message': 'Doctor added. Now set a schedule for each working day.',
        'doctor': _doctorJson(doctor),
      });
    } catch (e) {
      print('Create doctor error: $e');

      return jsonResponse(500, {'message': 'Failed to add the doctor.'});
    }
  }

  /// PATCH `/api/admin/doctors/<id>`
  /// Any of: name, specialty, hospital, feeUsd, experience, languages,
  /// available. Send "feeUsd": null to go back to the default fee.
  /// A new fee only applies to new bookings.
  Future<Response> updateDoctor(Request request, String id) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid doctor ID.'});
      }

      final data = await _readBody(request);

      if (data == null) {
        return _badBody();
      }

      final changes = <String, dynamic>{};

      for (final key in ['name', 'specialty', 'hospital']) {
        if (data.containsKey(key)) {
          final value = _text(data[key]);

          if (value == null) {
            return jsonResponse(400, {'message': '$key cannot be empty.'});
          }

          changes[key] = value;
        }
      }

      if (data.containsKey('experience')) {
        changes['experience'] = data['experience'] ?? '';
      }

      if (data.containsKey('languages')) {
        final languages = data['languages'];

        if (languages is! List || languages.any((l) => l is! String)) {
          return jsonResponse(400, {
            'message': 'languages must be a list of text.',
          });
        }

        changes['languages'] = languages;
      }

      if (data.containsKey('available')) {
        if (data['available'] is! bool) {
          return jsonResponse(400, {'message': 'available must be true or false.'});
        }

        changes['available'] = data['available'];
      }

      var clearFee = false;

      if (data.containsKey('feeUsd')) {
        if (data['feeUsd'] == null) {
          clearFee = true;
        } else {
          final feeUsd = parseFeeUsd(data['feeUsd']);

          if (feeUsd == null) {
            return jsonResponse(400, {'message': feeRangeMessage});
          }

          changes['feeUsd'] = feeUsd;
        }
      }

      if (changes.isEmpty && !clearFee) {
        return jsonResponse(400, {'message': 'Nothing to change.'});
      }

      if (await _findDoctor(id) == null) {
        return jsonResponse(404, {'message': 'Doctor not found.'});
      }

      final update = modify;

      changes.forEach((key, value) => update.set(key, value));

      if (clearFee) {
        update.unset('feeUsd');
      }

      await db.collection('doctors').updateOne(
        where.eq('_id', ObjectId.fromHexString(id)),
        update,
      );

      // Schedules and appointments keep a copy of the doctor's name.
      if (changes.containsKey('name')) {
        for (final collection in ['doctor_schedules', 'appointments']) {
          await db.collection(collection).updateMany(
            where.eq('doctorId', id),
            modify.set('doctorName', changes['name']),
          );
        }
      }

      final doctor = await _findDoctor(id);

      return jsonResponse(200, {
        'message': 'Doctor updated.',
        'doctor': _doctorJson(doctor!),
      });
    } catch (e) {
      print('Update doctor error: $e');

      return jsonResponse(500, {'message': 'Failed to update the doctor.'});
    }
  }

  // ---------------------------------------------------------------------------
  // Schedules (one document per weekday, repeating every week)
  // ---------------------------------------------------------------------------

  /// PUT `/api/admin/doctors/<id>/schedule/<day>`
  /// { "availableTimes": ["09:00", "10:00", "2:30 PM"] }
  ///
  /// Creates the schedule for that weekday, or replaces it if it exists.
  Future<Response> setSchedule(Request request, String id, String day) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid doctor ID.'});
      }

      final weekday = weekdayFromName(day);

      if (weekday == null) {
        return jsonResponse(400, {
          'message': 'The day must be a weekday name such as Tuesday.',
        });
      }

      final data = await _readBody(request);

      if (data == null) {
        return _badBody();
      }

      final times = _parseTimes(data['availableTimes']);

      if (times == null) {
        return jsonResponse(400, {
          'message':
              'availableTimes must be a non-empty list of times such as '
              '"09:00" or "2:30 PM".',
        });
      }

      final doctor = await _findDoctor(id);

      if (doctor == null) {
        return jsonResponse(404, {'message': 'Doctor not found.'});
      }

      final dayName = weekdayNames[weekday - 1];
      final schedules = db.collection('doctor_schedules');
      final existing = await _schedulesOnWeekday(id, weekday);

      Object scheduleId;

      if (existing.isEmpty) {
        final document = {
          '_id': ObjectId(),
          'doctorId': id,
          'doctorName': doctor['name'],
          'day': dayName,
          'availableTimes': times,
        };

        await schedules.insertOne(document);
        scheduleId = document['_id'] as ObjectId;
      } else {
        // Replace the first one and drop any duplicates for the same weekday,
        // so the times shown are exactly the times sent.
        scheduleId = existing.first['_id'] as ObjectId;

        await schedules.updateOne(
          where.eq('_id', scheduleId),
          modify
              .set('doctorName', doctor['name'])
              .set('day', dayName)
              .set('availableTimes', times),
        );

        for (final duplicate in existing.skip(1)) {
          await schedules.deleteOne(where.eq('_id', duplicate['_id']));
        }
      }

      return jsonResponse(200, {
        'message': 'Schedule saved.',
        'schedule': {
          'id': (scheduleId as ObjectId).oid,
          'doctorId': id,
          'doctorName': doctor['name'],
          'day': dayName,
          'availableTimes': times,
        },
      });
    } catch (e) {
      print('Set schedule error: $e');

      return jsonResponse(500, {'message': 'Failed to save the schedule.'});
    }
  }

  /// DELETE `/api/admin/doctors/<id>/schedule/<day>`
  Future<Response> deleteSchedule(Request request, String id, String day) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid doctor ID.'});
      }

      final weekday = weekdayFromName(day);

      if (weekday == null) {
        return jsonResponse(400, {
          'message': 'The day must be a weekday name such as Tuesday.',
        });
      }

      final existing = await _schedulesOnWeekday(id, weekday);

      if (existing.isEmpty) {
        return jsonResponse(404, {'message': 'No schedule for that day.'});
      }

      final schedules = db.collection('doctor_schedules');

      for (final schedule in existing) {
        await schedules.deleteOne(where.eq('_id', schedule['_id']));
      }

      final remaining = await schedules
          .find(where.eq('doctorId', id))
          .toList();

      return jsonResponse(200, {
        'message': 'Schedule removed.',
        'remainingDays': remaining.length,
        if (remaining.isEmpty)
          'warning':
              'This doctor now has no schedule at all. With no schedule, '
              'the booking check is skipped and any time is accepted. '
              'Set available to false instead if the doctor should not take '
              'bookings.',
      });
    } catch (e) {
      print('Delete schedule error: $e');

      return jsonResponse(500, {'message': 'Failed to remove the schedule.'});
    }
  }

  // ---------------------------------------------------------------------------
  // Accounts
  // ---------------------------------------------------------------------------

  /// POST /api/admin/doctor-accounts
  /// { "doctorId", "email", "password", "fullName"?, "phone"? }
  ///
  /// Gives an existing doctor a login. One login per doctor.
  Future<Response> createDoctorAccount(Request request) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      final data = await _readBody(request);

      if (data == null) {
        return _badBody();
      }

      final doctorId = _text(data['doctorId']);

      if (doctorId == null || !_objectIdPattern.hasMatch(doctorId)) {
        return jsonResponse(400, {'message': 'A valid doctorId is required.'});
      }

      final doctor = await _findDoctor(doctorId);

      if (doctor == null) {
        return jsonResponse(404, {'message': 'Doctor not found.'});
      }

      final taken = await db.collection('users').findOne(
        where.eq('doctorId', doctorId),
      );

      if (taken != null) {
        return jsonResponse(409, {
          'message': 'This doctor already has a login.',
        });
      }

      final created = await _createUser(
        data: data,
        role: 'doctor',
        doctorId: doctorId,
        defaultFullName: doctor['name']?.toString(),
      );

      if (created is Response) {
        return created;
      }

      return jsonResponse(201, {
        'message': 'Doctor login created.',
        'user': _userJson(created as Map<String, dynamic>),
      });
    } catch (e) {
      print('Create doctor account error: $e');

      return jsonResponse(500, {'message': 'Failed to create the login.'});
    }
  }

  /// POST /api/admin/admins  { "fullName", "email", "password", "phone"? }
  Future<Response> createAdminAccount(Request request) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      final data = await _readBody(request);

      if (data == null) {
        return _badBody();
      }

      final created = await _createUser(data: data, role: 'admin');

      if (created is Response) {
        return created;
      }

      return jsonResponse(201, {
        'message': 'Admin created.',
        'user': _userJson(created as Map<String, dynamic>),
      });
    } catch (e) {
      print('Create admin error: $e');

      return jsonResponse(500, {'message': 'Failed to create the admin.'});
    }
  }

  /// GET /api/admin/users?role=doctor|admin|patient
  Future<Response> listUsers(Request request) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      final role = request.url.queryParameters['role'];

      if (role != null && !_roles.contains(role)) {
        return jsonResponse(400, {
          'message': 'role must be patient, doctor or admin.',
        });
      }

      final users = await db
          .collection('users')
          .find(role == null ? where : where.eq('role', role))
          .toList();

      return Response.ok(
        jsonEncode(users.map(_userJson).toList()),
        headers: {'content-type': 'application/json'},
      );
    } catch (e) {
      print('List users error: $e');

      return jsonResponse(500, {'message': 'Failed to list users.'});
    }
  }

  /// PATCH `/api/admin/users/<id>/disabled`  { "disabled": true }
  ///
  /// A disabled account cannot log in, and its current tokens stop working.
  Future<Response> setDisabled(Request request, String id) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid user ID.'});
      }

      final data = await _readBody(request);

      if (data == null || data['disabled'] is! bool) {
        return jsonResponse(400, {
          'message': 'Send { "disabled": true } or { "disabled": false }.',
        });
      }

      if (id == authUserOf(request)?.id) {
        return jsonResponse(400, {
          'message': 'You cannot disable your own account.',
        });
      }

      final result = await db.collection('users').updateOne(
        where.eq('_id', ObjectId.fromHexString(id)),
        modify.set('disabled', data['disabled']),
      );

      if (result.nMatched == 0) {
        return jsonResponse(404, {'message': 'User not found.'});
      }

      return jsonResponse(200, {
        'message': data['disabled'] == true
            ? 'Account disabled.'
            : 'Account enabled.',
      });
    } catch (e) {
      print('Set disabled error: $e');

      return jsonResponse(500, {'message': 'Failed to update the account.'});
    }
  }
  // ---------------------------------------------------------------------------
  // Refunds (CutLuy has no refund API: the admin sends the money back by hand
  // and then marks the payment as refunded here)
  // ---------------------------------------------------------------------------

  /// GET `/api/admin/refunds?status=pending|refunded|all`  (default pending)
  ///
  /// Payments that received money but have no active appointment: paid late,
  /// or the appointment was cancelled after payment.
  Future<Response> listRefunds(Request request) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      final status = request.url.queryParameters['status'] ?? 'pending';

      if (!{'pending', 'refunded', 'all'}.contains(status)) {
        return jsonResponse(400, {
          'message': 'status must be pending, refunded or all.',
        });
      }

      var selector = where.eq('needsRefund', true);

      if (status == 'pending') {
        selector = selector.ne('refunded', true);
      } else if (status == 'refunded') {
        selector = selector.eq('refunded', true);
      }

      final payments = await db.collection('payments').find(selector).toList();

      payments.sort(
        (a, b) => '${a['refundFlaggedAt']}'.compareTo('${b['refundFlaggedAt']}'),
      );

      final patientIds = payments
          .map((p) => p['patientId']?.toString() ?? '')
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

      var totalUsd = 0.0;

      final items = payments.map((payment) {
        final patient = patients[payment['patientId']?.toString()];
        final appointmentId = payment['appointmentId'];
        final amount = payment['amount'];

        if (payment['refunded'] != true &&
            amount is num &&
            payment['currency'] == 'USD') {
          totalUsd += amount;
        }

        return {
          'paymentId': (payment['_id'] as ObjectId).oid,
          'appointmentId':
              appointmentId is ObjectId ? appointmentId.oid : '$appointmentId',
          'patient': {
            'id': payment['patientId'],
            'fullName': patient?['fullName'],
            'phone': patient?['phone'],
            'email': patient?['email'],
          },
          'amount': amount,
          'currency': payment['currency'],
          'reason': payment['refundReason'],
          'flaggedAt': payment['refundFlaggedAt'],
          'paidAt': payment['paidAt'],
          // The CutLuy payment that was actually paid, to find it in CutLuy.
          'cutluyPaymentId': payment['paidCutluyPaymentId'],
          'refunded': payment['refunded'] == true,
          'refundedAt': payment['refundedAt'],
          'refundNote': payment['refundNote'],
        };
      }).toList();

      return jsonResponse(200, {
        'count': items.length,
        // Money still to send back (USD payments not yet marked refunded).
        'pendingTotalUsd': double.parse(totalUsd.toStringAsFixed(2)),
        'refunds': items,
      });
    } catch (e) {
      print('List refunds error: $e');

      return jsonResponse(500, {'message': 'Failed to list refunds.'});
    }
  }

  /// PATCH `/api/admin/refunds/<paymentId>/refunded`  { "note": "..." }
  ///
  /// Marks a payment as refunded, after the money was sent back by hand.
  /// The note is optional (for example the bank transfer reference).
  Future<Response> markRefunded(Request request, String id) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid payment ID.'});
      }

      // The body is optional.
      var note = '';

      final raw = await request.readAsString();

      if (raw.trim().isNotEmpty) {
        Object? decoded;

        try {
          decoded = jsonDecode(raw);
        } on FormatException {
          return _badBody();
        }

        if (decoded is! Map<String, dynamic>) {
          return _badBody();
        }

        note = _text(decoded['note']) ?? '';

        if (note.length > 500) {
          return jsonResponse(400, {
            'message': 'The note can be at most 500 characters.',
          });
        }
      }

      final paymentId = ObjectId.fromHexString(id);
      final payments = db.collection('payments');

      // Only wins if the payment still waits for a refund, so a double click
      // or two admins cannot mark it twice.
      final update = await payments.updateOne(
        where.eq('_id', paymentId).eq('needsRefund', true).ne('refunded', true),
        modify
            .set('refunded', true)
            .set('refundedAt', DateTime.now().toUtc().toIso8601String())
            .set('refundedBy', authUserOf(request)?.id)
            .set('refundNote', note),
      );

      if (update.nMatched == 0) {
        final payment = await payments.findOne(where.eq('_id', paymentId));

        if (payment == null) {
          return jsonResponse(404, {'message': 'Payment not found.'});
        }

        return jsonResponse(409, {
          'message': payment['refunded'] == true
              ? 'This payment was already marked as refunded.'
              : 'This payment is not waiting for a refund.',
        });
      }

      final payment = await payments.findOne(where.eq('_id', paymentId));

      if (payment != null) {
        final appointment = payment['appointmentId'] == null
            ? null
            : await db
                .collection('appointments')
                .findOne(where.eq('_id', payment['appointmentId']));

        final what = appointment == null
            ? ''
            : ' for ${_notify.describe(appointment)}';

        await _notify.send(
          userId: payment['patientId'],
          type: 'refund_sent',
          title: 'Refund sent',
          message: 'Your refund of ${payment['amount']} '
              '${payment['currency'] ?? 'USD'}$what was sent.'
              '${note.isEmpty ? '' : ' Note: $note'}',
          appointmentId: payment['appointmentId'],
        );
      }

      return jsonResponse(200, {'message': 'Marked as refunded.'});
    } catch (e) {
      print('Mark refunded error: $e');

      return jsonResponse(500, {'message': 'Failed to update the refund.'});
    }
  }

  // ---------------------------------------------------------------------------
  // All appointments
  // ---------------------------------------------------------------------------

  static const Set<String> _appointmentStatuses = {
    'pending_payment',
    'confirmed',
    'completed',
    'cancelled',
    'expired',
  };

  /// GET `/api/admin/appointments`
  ///
  /// Optional filters: `doctorId`, `patientId`, `date` (YYYY-MM-DD), `status`.
  /// Paging: `limit` (1 to 200, default 50) and `skip`. Newest date first.
  Future<Response> listAppointments(Request request) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      final query = request.url.queryParameters;

      final doctorId = query['doctorId'];
      final patientId = query['patientId'];
      final rawDate = query['date'];
      final status = query['status'];

      final date = rawDate == null ? null : normalizeDate(rawDate);
      final limit = int.tryParse(query['limit'] ?? '') ?? 50;
      final skip = int.tryParse(query['skip'] ?? '') ?? 0;

      if (doctorId != null && !_objectIdPattern.hasMatch(doctorId)) {
        return jsonResponse(400, {'message': 'Invalid doctorId.'});
      }

      if (patientId != null && !_objectIdPattern.hasMatch(patientId)) {
        return jsonResponse(400, {'message': 'Invalid patientId.'});
      }

      if (rawDate != null && date == null) {
        return jsonResponse(400, {'message': 'date must be YYYY-MM-DD.'});
      }

      if (status != null && !_appointmentStatuses.contains(status)) {
        return jsonResponse(400, {
          'message':
              'status must be one of: ${_appointmentStatuses.join(', ')}.',
        });
      }

      if (limit < 1 || limit > 200 || skip < 0) {
        return jsonResponse(400, {
          'message': 'limit must be 1 to 200 and skip 0 or more.',
        });
      }

      // A new selector each time: the one used for the page is changed by
      // sorting and paging, the one used for the total must not be.
      SelectorBuilder filters() {
        var selector = where;

        if (doctorId != null) {
          selector = selector.eq('doctorId', doctorId);
        }

        if (patientId != null) {
          selector = selector.eq('patientId', patientId);
        }

        if (date != null) {
          selector = selector.eq('date', date);
        }

        if (status != null) {
          selector = selector.eq('status', status);
        }

        return selector;
      }

      final appointmentsCollection = db.collection('appointments');
      final total = await appointmentsCollection.count(filters());

      final appointments = await appointmentsCollection
          .find(
            filters()
                .sortBy('date', descending: true)
                .sortBy('time', descending: true)
                .skip(skip)
                .limit(limit),
          )
          .toList();

      final patientIds = appointments
          .map((a) => a['patientId']?.toString() ?? '')
          .where(_objectIdPattern.hasMatch)
          .toSet()
          .map(ObjectId.fromHexString)
          .toList();

      final patients = <String, Map<String, dynamic>>{};
      final payments = <String, Map<String, dynamic>>{};

      if (patientIds.isNotEmpty) {
        final found = await db
            .collection('users')
            .find(where.oneFrom('_id', patientIds))
            .toList();

        for (final patient in found) {
          patients[(patient['_id'] as ObjectId).oid] = patient;
        }
      }

      if (appointments.isNotEmpty) {
        final found = await db
            .collection('payments')
            .find(
              where.oneFrom(
                'appointmentId',
                appointments.map((a) => a['_id']).toList(),
              ),
            )
            .toList();

        for (final payment in found) {
          final appointmentId = payment['appointmentId'];

          if (appointmentId is ObjectId) {
            payments[appointmentId.oid] = payment;
          }
        }
      }

      final items = appointments.map((appointment) {
        final id = (appointment['_id'] as ObjectId).oid;
        final patient = patients[appointment['patientId']?.toString()];
        final payment = payments[id];

        return {
          'id': id,
          'date': appointment['date'],
          'time': appointment['time'],
          'status': appointment['status'],
          'reason': appointment['reason'],
          'doctor': {
            'id': appointment['doctorId'],
            'name': appointment['doctorName'],
          },
          'patient': {
            'id': appointment['patientId'],
            'fullName': patient?['fullName'],
            'phone': patient?['phone'],
          },
          'payment': payment == null
              ? null
              : {
                  'status': payment['status'],
                  'amount': payment['amount'],
                  'currency': payment['currency'],
                  'needsRefund': payment['needsRefund'] == true,
                  'refunded': payment['refunded'] == true,
                },
          if (appointment['payBy'] != null) 'payBy': appointment['payBy'],
          'createdAt': appointment['createdAt'],
        };
      }).toList();

      return jsonResponse(200, {
        'total': total,
        'limit': limit,
        'skip': skip,
        'appointments': items,
      });
    } catch (e) {
      print('List appointments error: $e');

      return jsonResponse(500, {'message': 'Failed to list appointments.'});
    }
  }
}
