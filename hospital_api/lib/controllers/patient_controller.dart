import 'dart:convert';
import 'dart:io';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/services/auth_service.dart';
import 'package:hospital_api/services/password_hasher.dart';

class PatientController {
  final Db db;
  final AuthService authService;

  PatientController(this.db, this.authService);

  // POST: Register a new patient
  Future<Response> registerPatient(Request request) async {
    try {
      final body = await request.readAsString();
      final data = jsonDecode(body);

      if (data is! Map<String, dynamic>) {
        return Response.badRequest(
          body: jsonEncode({'message': 'Invalid request body.'}),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final fullName = data['fullName']?.toString().trim() ?? '';
      final email = data['email']?.toString().trim().toLowerCase() ?? '';
      final phone = data['phone']?.toString().trim() ?? '';
      final password = data['password']?.toString() ?? '';

      if (fullName.isEmpty ||
          email.isEmpty ||
          phone.isEmpty ||
          password.isEmpty) {
        return Response.badRequest(
          body: jsonEncode({
            'message': 'Full name, email, phone, and password are required.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
        return Response.badRequest(
          body: jsonEncode({'message': 'Invalid email address.'}),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      if (password.length < 8 || password.length > 128) {
        return Response.badRequest(
          body: jsonEncode({
            'message': 'Password must be 8 to 128 characters long.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final users = db.collection('users');

      // Check whether the email is already registered.
      final existingPatient = await users.findOne(
        where.eq('email', email),
      );

      if (existingPatient != null) {
        return Response(
          409,
          body: jsonEncode({
            'message': 'Email is already registered.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      final patientId = ObjectId();

      // Only the hash is stored, never the password itself.
      final passwordHash = await hashPassword(
        password,
        iterations: authService.passwordIterations,
      );

      final patient = {
        '_id': patientId,
        'fullName': fullName,
        'email': email,
        'phone': phone,
        'passwordHash': passwordHash,
        'role': 'patient',
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      };

      final inserted = await users.insertOne(patient);

      // The unique email index rejects a second registration that slipped
      // past the check above.
      if (!inserted.isSuccess) {
        return Response(
          409,
          body: jsonEncode({
            'message': 'Email is already registered.',
          }),
          headers: {
            HttpHeaders.contentTypeHeader: 'application/json',
          },
        );
      }

      return Response(
        201,
        body: jsonEncode({
          'message': 'Patient registered successfully.',
          'token': authService.createToken(
            userId: patientId.oid,
            role: 'patient',
          ),
          'tokenType': 'Bearer',
          'expiresIn': authService.tokenLifetime.inSeconds,
          'patient': {
            'id': patientId.oid,
            'fullName': fullName,
            'email': email,
            'phone': phone,
            'role': 'patient',
          },
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );

    } on FormatException {
      return Response.badRequest(
        body: jsonEncode({'message': 'Invalid JSON format.'}),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    } catch (e, stackTrace) {
      print('Patient registration error: $e');
      print(stackTrace);

      return Response(
        500,
        body: jsonEncode({
          'message': 'Failed to register patient.',
        }),
        headers: {
          HttpHeaders.contentTypeHeader: 'application/json',
        },
      );
    }
  }
}
