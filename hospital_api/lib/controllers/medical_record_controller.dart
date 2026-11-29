import 'dart:convert';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';
import 'package:hospital_api/services/auth_service.dart';
import 'package:hospital_api/services/notification_service.dart';
import 'package:hospital_api/utils/slot.dart';

/// Medical records: what the doctor wrote about one appointment.
///
/// - A doctor writes one record per appointment of their own (confirmed or
///   completed) and can change it later.
/// - A patient reads only their own records.
/// - A doctor reads only the records they wrote.
/// - An admin can read any record.
class MedicalRecordController {
  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-fA-F]{24}$');

  static const int _maxDiagnosis = 500;
  static const int _maxNotes = 5000;
  static const int _maxPrescriptions = 20;
  static const int _maxPrescriptionText = 200;

  final Db db;

  MedicalRecordController(this.db);

  late final NotificationService _notify = NotificationService(db);

  DbCollection get _records => db.collection('medical_records');

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>?> _readBody(Request request) async {
    try {
      final decoded = jsonDecode(await request.readAsString());

      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  String _idText(Object? id) => id is ObjectId ? id.oid : id.toString();

  bool _isDuplicateKey(Object error) {
    final text = error.toString().toLowerCase();

    return text.contains('e11000') || text.contains('duplicate key');
  }

  Map<String, dynamic> _json(Map<String, dynamic> record) {
    return {
      'id': _idText(record['_id']),
      'appointmentId': record['appointmentId'],
      'patientId': record['patientId'],
      'patientName': record['patientName'],
      'doctorId': record['doctorId'],
      'doctorName': record['doctorName'],
      'hospital': record['hospital'],
      'visitDate': record['visitDate'],
      'visitTime': record['visitTime'],
      'diagnosis': record['diagnosis'],
      'notes': record['notes'] ?? '',
      'prescriptions': record['prescriptions'] ?? [],
      'followUpDate': record['followUpDate'],
      'createdAt': record['createdAt'],
      'updatedAt': record['updatedAt'],
    };
  }

  /// Checks the fields a doctor sent and puts the valid ones in [into].
  /// Returns an error message, or null when everything is fine.
  ///
  /// When [requireDiagnosis] is true (a new record), diagnosis must be sent.
  String? _readFields(
    Map<String, dynamic> data,
    Map<String, dynamic> into, {
    required bool requireDiagnosis,
  }) {
    if (requireDiagnosis || data.containsKey('diagnosis')) {
      final diagnosis = data['diagnosis']?.toString().trim() ?? '';

      if (diagnosis.isEmpty) {
        return 'diagnosis is required.';
      }

      if (diagnosis.length > _maxDiagnosis) {
        return 'diagnosis can be at most $_maxDiagnosis characters.';
      }

      into['diagnosis'] = diagnosis;
    }

    if (data.containsKey('notes')) {
      final notes = data['notes']?.toString().trim() ?? '';

      if (notes.length > _maxNotes) {
        return 'notes can be at most $_maxNotes characters.';
      }

      into['notes'] = notes;
    }

    if (data.containsKey('prescriptions')) {
      final list = data['prescriptions'] ?? <dynamic>[];

      if (list is! List || list.length > _maxPrescriptions) {
        return 'prescriptions must be a list of at most $_maxPrescriptions '
            'items, for example [{"medicine": "Paracetamol 500mg", '
            '"dosage": "1 tablet", "instructions": "3 times a day"}].';
      }

      final prescriptions = <Map<String, String>>[];

      for (final item in list) {
        if (item is! Map) {
          return 'Each prescription must be an object with medicine, '
              'dosage and instructions.';
        }

        String text(String key) => item[key]?.toString().trim() ?? '';

        final medicine = text('medicine');

        if (medicine.isEmpty) {
          return 'Each prescription needs a medicine.';
        }

        final entry = {
          'medicine': medicine,
          'dosage': text('dosage'),
          'instructions': text('instructions'),
        };

        if (entry.values.any((v) => v.length > _maxPrescriptionText)) {
          return 'Prescription fields can be at most $_maxPrescriptionText '
              'characters.';
        }

        prescriptions.add(entry);
      }

      into['prescriptions'] = prescriptions;
    }

    if (data.containsKey('followUpDate')) {
      final raw = data['followUpDate']?.toString().trim() ?? '';

      if (raw.isEmpty) {
        into['followUpDate'] = null;
      } else {
        final date = normalizeDate(raw);

        if (date == null) {
          return 'followUpDate must be YYYY-MM-DD, for example 2026-12-20.';
        }

        into['followUpDate'] = date;
      }
    }

    return null;
  }

  /// Can [user] read [record]?
  bool _canRead(AuthUser user, Map<String, dynamic> record) {
    if (user.isAdmin) {
      return true;
    }

    if (user.isDoctor) {
      return record['doctorId'] == user.doctorId;
    }

    return record['patientId'] == user.id;
  }

  // ---------------------------------------------------------------------------
  // Doctor
  // ---------------------------------------------------------------------------

  /// POST `/api/doctor/appointments/<id>/medical-record`
  /// { "diagnosis", "notes"?, "prescriptions"?, "followUpDate"? }
  Future<Response> create(Request request, String id) async {
    final denied = denyUnlessDoctor(request);

    if (denied != null) {
      return denied;
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid appointment ID.'});
      }

      final data = await _readBody(request);

      if (data == null) {
        return jsonResponse(400, {'message': 'Send a JSON object as the body.'});
      }

      final doctorId = authUserOf(request)!.doctorId!;

      final appointment = await db.collection('appointments').findOne(
        where.eq('_id', ObjectId.fromHexString(id)),
      );

      // Another doctor's appointment looks the same as a missing one.
      if (appointment == null || appointment['doctorId'] != doctorId) {
        return jsonResponse(404, {'message': 'Appointment not found.'});
      }

      final status = appointment['status'];

      if (status != 'confirmed' && status != 'completed') {
        return jsonResponse(409, {
          'message': 'You can only write a record for a paid (confirmed) or '
              'completed appointment. This one is $status.',
        });
      }

      if (await _records.findOne(where.eq('appointmentId', id)) != null) {
        return jsonResponse(409, {
          'message': 'This appointment already has a medical record. '
              'Use PATCH /api/doctor/medical-records/<id> to change it.',
        });
      }

      final fields = <String, dynamic>{};
      final problem = _readFields(data, fields, requireDiagnosis: true);

      if (problem != null) {
        return jsonResponse(400, {'message': problem});
      }

      final patientId = appointment['patientId']?.toString();
      final patient = patientId != null && _objectIdPattern.hasMatch(patientId)
          ? await db.collection('users').findOne(
              where.eq('_id', ObjectId.fromHexString(patientId)),
            )
          : null;

      final record = <String, dynamic>{
        '_id': ObjectId(),
        'appointmentId': id,
        'patientId': patientId,
        'patientName': patient?['fullName'],
        'doctorId': doctorId,
        'doctorName': appointment['doctorName'],
        'hospital': appointment['hospital'],
        'visitDate': appointment['date'],
        'visitTime': appointment['time'],
        'notes': '',
        'prescriptions': <Map<String, String>>[],
        'followUpDate': null,
        ...fields,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      };

      final inserted = await _records.insertOne(record);

      if (!inserted.isSuccess) {
        return jsonResponse(409, {
          'message': 'This appointment already has a medical record.',
        });
      }

      await _notify.toPatient(
        appointment,
        type: 'medical_record_added',
        title: 'New medical record',
        message: '${appointment['doctorName'] ?? 'Your doctor'} added a '
            'medical record for your visit on ${appointment['date']}.',
      );

      return jsonResponse(201, {
        'message': 'Medical record saved.',
        'record': _json(record),
      });
    } catch (e) {
      if (_isDuplicateKey(e)) {
        return jsonResponse(409, {
          'message': 'This appointment already has a medical record.',
        });
      }

      print('Create medical record error: $e');

      return jsonResponse(500, {'message': 'Failed to save the record.'});
    }
  }

  /// PATCH `/api/doctor/medical-records/<id>`
  /// Any of { "diagnosis", "notes", "prescriptions", "followUpDate" }.
  /// Only the doctor who wrote the record.
  Future<Response> update(Request request, String id) async {
    final denied = denyUnlessDoctor(request);

    if (denied != null) {
      return denied;
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid record ID.'});
      }

      final data = await _readBody(request);

      if (data == null) {
        return jsonResponse(400, {'message': 'Send a JSON object as the body.'});
      }

      final fields = <String, dynamic>{};
      final problem = _readFields(data, fields, requireDiagnosis: false);

      if (problem != null) {
        return jsonResponse(400, {'message': problem});
      }

      if (fields.isEmpty) {
        return jsonResponse(400, {
          'message': 'Send diagnosis, notes, prescriptions or followUpDate.',
        });
      }

      final doctorId = authUserOf(request)!.doctorId!;
      final selector = where
          .eq('_id', ObjectId.fromHexString(id))
          .eq('doctorId', doctorId);

      final update = modify;

      fields.forEach((key, value) => update.set(key, value));
      update.set('updatedAt', DateTime.now().toUtc().toIso8601String());

      final result = await _records.updateOne(selector, update);

      if (result.nMatched == 0) {
        return jsonResponse(404, {'message': 'Record not found.'});
      }

      final saved = await _records.findOne(
        where.eq('_id', ObjectId.fromHexString(id)),
      );

      return jsonResponse(200, {
        'message': 'Medical record updated.',
        'record': _json(saved!),
      });
    } catch (e) {
      print('Update medical record error: $e');

      return jsonResponse(500, {'message': 'Failed to update the record.'});
    }
  }

  /// GET /api/doctor/medical-records?patientId=
  /// Records this doctor wrote, newest visit first.
  Future<Response> doctorRecords(Request request) async {
    final denied = denyUnlessDoctor(request);

    if (denied != null) {
      return denied;
    }

    try {
      final doctorId = authUserOf(request)!.doctorId!;
      final patientId = request.url.queryParameters['patientId']?.trim();

      var selector = where.eq('doctorId', doctorId);

      if (patientId != null && patientId.isNotEmpty) {
        selector = selector.eq('patientId', patientId);
      }

      final records = await _records
          .find(selector
              .sortBy('visitDate', descending: true)
              .sortBy('visitTime', descending: true))
          .toList();

      return jsonResponse(200, {
        'count': records.length,
        'records': records.map(_json).toList(),
      });
    } catch (e) {
      print('Doctor records error: $e');

      return jsonResponse(500, {'message': 'Failed to load records.'});
    }
  }

  // ---------------------------------------------------------------------------
  // Patient (and shared)
  // ---------------------------------------------------------------------------

  /// GET /api/medical-records/mine
  /// The logged-in patient's records, newest visit first.
  Future<Response> myRecords(Request request) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      final records = await _records
          .find(where
              .eq('patientId', user.id)
              .sortBy('visitDate', descending: true)
              .sortBy('visitTime', descending: true))
          .toList();

      return jsonResponse(200, {
        'count': records.length,
        'records': records.map(_json).toList(),
      });
    } catch (e) {
      print('My records error: $e');

      return jsonResponse(500, {'message': 'Failed to load your records.'});
    }
  }

  /// GET `/api/medical-records/<id>`
  /// The patient it belongs to, the doctor who wrote it, or an admin.
  Future<Response> getOne(Request request, String id) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid record ID.'});
      }

      final record = await _records.findOne(
        where.eq('_id', ObjectId.fromHexString(id)),
      );

      // A record the user may not see looks the same as a missing one.
      if (record == null || !_canRead(user, record)) {
        return jsonResponse(404, {'message': 'Record not found.'});
      }

      return jsonResponse(200, {'record': _json(record)});
    } catch (e) {
      print('Get medical record error: $e');

      return jsonResponse(500, {'message': 'Failed to load the record.'});
    }
  }

  /// GET `/api/appointments/<id>/medical-record`
  /// The record of one appointment, for the same people as above.
  Future<Response> forAppointment(Request request, String id) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid appointment ID.'});
      }

      final record = await _records.findOne(where.eq('appointmentId', id));

      if (record == null || !_canRead(user, record)) {
        return jsonResponse(404, {
          'message': 'This appointment has no medical record yet.',
        });
      }

      return jsonResponse(200, {'record': _json(record)});
    } catch (e) {
      print('Appointment record error: $e');

      return jsonResponse(500, {'message': 'Failed to load the record.'});
    }
  }
}
