import 'dart:convert';
import 'dart:io';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/services/auth_service.dart';

const String _authUserKey = 'authUser';

Response jsonResponse(int statusCode, Map<String, dynamic> data) {
  return Response(
    statusCode,
    body: jsonEncode(data),
    headers: {HttpHeaders.contentTypeHeader: 'application/json'},
  );
}

/// The logged-in user for this request, or null on a public route.
AuthUser? authUserOf(Request request) {
  final user = request.context[_authUserKey];

  return user is AuthUser ? user : null;
}

/// Returns an error response unless the logged-in user owns the record
/// (or is an admin). Returns null when access is allowed.
Response? denyUnlessOwner(Request request, Object? patientId) {
  final user = authUserOf(request);

  if (user == null) {
    return jsonResponse(401, {'message': 'Please log in.'});
  }

  if (!user.canAccessPatient(patientId?.toString())) {
    return jsonResponse(403, {
      'message': 'You do not have access to this record.',
    });
  }

  return null;
}

/// Returns an error response unless the logged-in user is an admin.
/// Returns null when access is allowed.
Response? denyUnlessAdmin(Request request) {
  final user = authUserOf(request);

  if (user == null) {
    return jsonResponse(401, {'message': 'Please log in.'});
  }

  if (!user.isAdmin) {
    return jsonResponse(403, {'message': 'Administrators only.'});
  }

  return null;
}

/// Returns an error response unless the logged-in user is a doctor with a
/// linked doctor record. Returns null when access is allowed.
Response? denyUnlessDoctor(Request request) {
  final user = authUserOf(request);

  if (user == null) {
    return jsonResponse(401, {'message': 'Please log in.'});
  }

  if (!user.isDoctor) {
    return jsonResponse(403, {'message': 'Doctors only.'});
  }

  return null;
}

final RegExp _objectIdPattern = RegExp(r'^[0-9a-fA-F]{24}$');

/// Routes that work without logging in. Everything else needs a token.
bool _isPublic(Request request) {
  final method = request.method.toUpperCase();
  final path = '/${request.url.path}';

  if (method == 'GET') {
    return path == '/api/test' ||
        path == '/api/doctors' ||
        path.startsWith('/api/doctors/');
  }

  if (method == 'POST') {
    return path == '/api/patients/register' ||
        path == '/api/auth/login' ||
        // Called by CutLuy's servers. Verified by its signature, not a token.
        path == '/api/payments/callback';
  }

  return false;
}

/// Requires `Authorization: Bearer <token>` on every non-public route.
///
/// Besides checking the token, it loads the account from the database, so:
/// - logging out or changing the password (which raise `tokenVersion`) ends
///   every older token at once,
/// - a deleted or disabled account is locked out immediately,
/// - the role and doctor link always come from the database, never from the
///   token, so changing a role takes effect on the next request.
Middleware authMiddleware(AuthService authService, Db db) {
  return (Handler innerHandler) {
    return (Request request) async {
      if (_isPublic(request)) {
        return innerHandler(request);
      }

      final header = request.headers['authorization'] ?? '';

      if (!header.toLowerCase().startsWith('bearer ')) {
        return jsonResponse(401, {'message': 'Please log in.'});
      }

      final claims = authService.verifyToken(header.substring(7).trim());

      if (claims == null || !_objectIdPattern.hasMatch(claims.id)) {
        return jsonResponse(401, {
          'message': 'Your session is invalid or has expired. Log in again.',
        });
      }

      Map<String, dynamic>? account;

      try {
        account = await db.collection('users').findOne(
          where.eq('_id', ObjectId.fromHexString(claims.id)),
        );
      } catch (e) {
        print('Auth lookup error: $e');

        return jsonResponse(500, {'message': 'Could not check your login.'});
      }

      if (account == null) {
        return jsonResponse(401, {'message': 'This account no longer exists.'});
      }

      final currentVersion = (account['tokenVersion'] as num?)?.toInt() ?? 0;

      if (currentVersion != claims.tokenVersion) {
        return jsonResponse(401, {
          'message': 'You were logged out. Log in again.',
        });
      }

      if (account['disabled'] == true) {
        return jsonResponse(403, {'message': 'This account is disabled.'});
      }

      final user = AuthUser(
        id: claims.id,
        role: account['role']?.toString() ?? 'patient',
        doctorId: account['doctorId']?.toString(),
        tokenVersion: currentVersion,
      );

      return innerHandler(request.change(context: {_authUserKey: user}));
    };
  };
}
