import 'dart:convert';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';
import 'package:hospital_api/services/auth_service.dart';
import 'package:hospital_api/services/password_hasher.dart';

class _FailedLogins {
  int count = 0;
  DateTime firstFailure = DateTime.now();
}

class AuthController {
  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-fA-F]{24}$');

  static const int _maxFailedLogins = 5;
  static const Duration _lockWindow = Duration(minutes: 15);

  final Db db;
  final AuthService authService;

  // Failed logins per email, kept in memory (reset when the server restarts).
  final Map<String, _FailedLogins> _failedLogins = {};

  // Verified when the email is unknown, so a wrong email takes as long as a
  // wrong password and does not reveal which emails are registered.
  late final Future<String> _dummyHash = hashPassword(
    'not-a-real-password',
    iterations: authService.passwordIterations,
  );

  AuthController({required this.db, required this.authService});

  Duration? _lockRemaining(String email) {
    final entry = _failedLogins[email];

    if (entry == null) {
      return null;
    }

    final elapsed = DateTime.now().difference(entry.firstFailure);

    if (elapsed >= _lockWindow) {
      _failedLogins.remove(email);
      return null;
    }

    return entry.count >= _maxFailedLogins ? _lockWindow - elapsed : null;
  }

  void _recordFailure(String email) {
    // Keep the map from growing without limit.
    if (_failedLogins.length > 10000) {
      final now = DateTime.now();

      _failedLogins.removeWhere(
        (_, entry) => now.difference(entry.firstFailure) >= _lockWindow,
      );
    }

    _failedLogins.putIfAbsent(email, _FailedLogins.new).count++;
  }

  /// POST /api/auth/login  { "email": "...", "password": "..." }
  Future<Response> login(Request request) async {
    try {
      final decoded = jsonDecode(await request.readAsString());

      if (decoded is! Map<String, dynamic>) {
        return jsonResponse(400, {'message': 'Invalid request body.'});
      }

      final email = decoded['email']?.toString().trim().toLowerCase() ?? '';
      final password = decoded['password']?.toString() ?? '';

      if (email.isEmpty || password.isEmpty) {
        return jsonResponse(400, {
          'message': 'Email and password are required.',
        });
      }

      final lock = _lockRemaining(email);

      if (lock != null) {
        return jsonResponse(429, {
          'message': 'Too many failed logins. Try again later.',
          'retryAfterSeconds': lock.inSeconds,
        });
      }

      final user = await db.collection('users').findOne(
        where.eq('email', email),
      );

      final storedHash = user?['passwordHash']?.toString();

      final passwordMatches = await verifyPassword(
        password,
        storedHash ?? await _dummyHash,
      );

      if (user == null || storedHash == null || !passwordMatches) {
        _recordFailure(email);

        return jsonResponse(401, {'message': 'Invalid email or password.'});
      }

      if (user['disabled'] == true) {
        return jsonResponse(403, {'message': 'This account is disabled.'});
      }

      _failedLogins.remove(email);

      final userId = (user['_id'] as ObjectId).oid;
      final role = user['role']?.toString() ?? 'patient';

      return jsonResponse(200, {
        'message': 'Logged in successfully.',
        'token': authService.createToken(
          userId: userId,
          role: role,
          tokenVersion: (user['tokenVersion'] as num?)?.toInt() ?? 0,
        ),
        'tokenType': 'Bearer',
        'expiresIn': authService.tokenLifetime.inSeconds,
        'patient': {
          'id': userId,
          'fullName': user['fullName'],
          'email': user['email'],
          'phone': user['phone'],
          'role': role,
          if (user['doctorId'] != null) 'doctorId': user['doctorId'],
        },
      });
    } on FormatException {
      return jsonResponse(400, {'message': 'Invalid JSON format.'});
    } catch (e) {
      print('Login error: $e');

      return jsonResponse(500, {'message': 'Failed to log in.'});
    }
  }

  /// GET /api/auth/me  (needs a token)
  Future<Response> me(Request request) async {
    try {
      final authUser = authUserOf(request);

      if (authUser == null || !_objectIdPattern.hasMatch(authUser.id)) {
        return jsonResponse(401, {'message': 'Please log in.'});
      }

      final user = await db.collection('users').findOne(
        where.eq('_id', ObjectId.fromHexString(authUser.id)),
      );

      if (user == null) {
        return jsonResponse(401, {'message': 'This account no longer exists.'});
      }

      return jsonResponse(200, {
        'patient': {
          'id': authUser.id,
          'fullName': user['fullName'],
          'email': user['email'],
          'phone': user['phone'],
          'role': user['role'],
          if (user['doctorId'] != null) 'doctorId': user['doctorId'],
        },
      });
    } catch (e) {
      print('Get current user error: $e');

      return jsonResponse(500, {'message': 'Failed to load your account.'});
    }
  }
  /// POST /api/auth/logout  (needs a token)
  ///
  /// Ends every session of this account: all tokens issued so far, on every
  /// device, stop working. The app should also delete its saved token.
  Future<Response> logout(Request request) async {
    try {
      final authUser = authUserOf(request);

      if (authUser == null || !_objectIdPattern.hasMatch(authUser.id)) {
        return jsonResponse(401, {'message': 'Please log in.'});
      }

      await db.collection('users').updateOne(
        where.eq('_id', ObjectId.fromHexString(authUser.id)),
        modify.inc('tokenVersion', 1),
      );

      return jsonResponse(200, {'message': 'Logged out.'});
    } catch (e) {
      print('Logout error: $e');

      return jsonResponse(500, {'message': 'Failed to log out.'});
    }
  }

  /// POST /api/auth/change-password
  /// { "currentPassword": "...", "newPassword": "..." }  (needs a token)
  ///
  /// Every older token stops working. The answer contains a fresh token so
  /// the device that changed the password stays logged in.
  Future<Response> changePassword(Request request) async {
    try {
      final authUser = authUserOf(request);

      if (authUser == null || !_objectIdPattern.hasMatch(authUser.id)) {
        return jsonResponse(401, {'message': 'Please log in.'});
      }

      final decoded = jsonDecode(await request.readAsString());

      if (decoded is! Map<String, dynamic>) {
        return jsonResponse(400, {'message': 'Invalid request body.'});
      }

      final currentPassword = decoded['currentPassword']?.toString() ?? '';
      final newPassword = decoded['newPassword']?.toString() ?? '';

      if (currentPassword.isEmpty || newPassword.isEmpty) {
        return jsonResponse(400, {
          'message': 'currentPassword and newPassword are required.',
        });
      }

      if (newPassword.length < 8 || newPassword.length > 128) {
        return jsonResponse(400, {
          'message': 'Password must be 8 to 128 characters long.',
        });
      }

      if (newPassword == currentPassword) {
        return jsonResponse(400, {
          'message': 'The new password must be different from the old one.',
        });
      }

      final userObjectId = ObjectId.fromHexString(authUser.id);
      final user = await db.collection('users').findOne(
        where.eq('_id', userObjectId),
      );

      final storedHash = user?['passwordHash']?.toString();

      if (user == null || storedHash == null) {
        return jsonResponse(401, {'message': 'This account no longer exists.'});
      }

      // Wrong guesses here count towards the same lock as wrong logins, so
      // someone holding a stolen token cannot guess the password.
      final email = user['email']?.toString().toLowerCase() ?? authUser.id;
      final lock = _lockRemaining(email);

      if (lock != null) {
        return jsonResponse(429, {
          'message': 'Too many failed attempts. Try again later.',
          'retryAfterSeconds': lock.inSeconds,
        });
      }

      if (!await verifyPassword(currentPassword, storedHash)) {
        _recordFailure(email);

        return jsonResponse(400, {'message': 'Current password is incorrect.'});
      }

      _failedLogins.remove(email);

      final newHash = await hashPassword(
        newPassword,
        iterations: authService.passwordIterations,
      );

      final newVersion = ((user['tokenVersion'] as num?)?.toInt() ?? 0) + 1;

      await db.collection('users').updateOne(
        where.eq('_id', userObjectId),
        modify
            .set('passwordHash', newHash)
            .set('tokenVersion', newVersion)
            .set('passwordChangedAt', DateTime.now().toUtc().toIso8601String()),
      );

      return jsonResponse(200, {
        'message': 'Password changed. Other devices were logged out.',
        'token': authService.createToken(
          userId: authUser.id,
          role: user['role']?.toString() ?? 'patient',
          tokenVersion: newVersion,
        ),
        'tokenType': 'Bearer',
        'expiresIn': authService.tokenLifetime.inSeconds,
      });
    } on FormatException {
      return jsonResponse(400, {'message': 'Invalid JSON format.'});
    } catch (e) {
      print('Change password error: $e');

      return jsonResponse(500, {'message': 'Failed to change the password.'});
    }
  }
}
