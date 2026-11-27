import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dotenv/dotenv.dart';

import 'package:hospital_api/services/password_hasher.dart';

/// The logged-in user, taken from a verified token.
class AuthUser {
  final String id;

  /// `patient`, `doctor` or `admin`.
  final String role;

  /// For doctor accounts: the `_id` (as text) of the doctor's record in the
  /// `doctors` collection. Null for everyone else.
  final String? doctorId;

  /// Counts how many times this user's tokens were revoked (logout, password
  /// change). A token is only valid while its number matches the account's.
  final int tokenVersion;

  const AuthUser({
    required this.id,
    required this.role,
    this.doctorId,
    this.tokenVersion = 0,
  });

  bool get isAdmin => role == 'admin';

  bool get isDoctor => role == 'doctor' && doctorId != null;

  /// Patients may only touch their own records. Admins may touch any.
  bool canAccessPatient(String? patientId) {
    return isAdmin || (patientId != null && patientId == id);
  }
}

/// Creates and verifies login tokens (JWT, signed with HMAC-SHA256).
class AuthService {
  final String _secret;
  final Duration tokenLifetime;
  final int passwordIterations;

  AuthService({
    required String secret,
    this.tokenLifetime = const Duration(days: 7),
    this.passwordIterations = defaultPasswordIterations,
  }) : _secret = secret {
    if (secret.length < 32) {
      throw StateError(
        'JWT_SECRET must be at least 32 characters. '
        'Generate one with: openssl rand -hex 32',
      );
    }
  }

  /// Reads JWT_SECRET (required), JWT_EXPIRES_HOURS and
  /// PASSWORD_HASH_ITERATIONS (both optional) from .env or the environment.
  factory AuthService.fromEnv() {
    final env = DotEnv(includePlatformEnvironment: true)..load();

    final secret = env['JWT_SECRET']?.trim() ?? '';

    if (secret.isEmpty) {
      throw StateError(
        'JWT_SECRET is missing from .env. '
        'Generate one with: openssl rand -hex 32',
      );
    }

    final hours = int.tryParse(env['JWT_EXPIRES_HOURS']?.trim() ?? '');
    final iterations = int.tryParse(
      env['PASSWORD_HASH_ITERATIONS']?.trim() ?? '',
    );

    return AuthService(
      secret: secret,
      tokenLifetime: hours != null && hours > 0
          ? Duration(hours: hours)
          : const Duration(days: 7),
      passwordIterations: iterations != null && iterations >= 100000
          ? iterations
          : defaultPasswordIterations,
    );
  }

  String _encode(List<int> bytes) {
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  List<int> _decode(String value) {
    return base64Url.decode(base64Url.normalize(value));
  }

  List<int> _sign(String signingInput) {
    return Hmac(sha256, utf8.encode(_secret))
        .convert(utf8.encode(signingInput))
        .bytes;
  }

  /// Create a signed token for a user.
  String createToken({
    required String userId,
    required String role,
    int tokenVersion = 0,
  }) {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

    final header = _encode(
      utf8.encode(jsonEncode({'alg': 'HS256', 'typ': 'JWT'})),
    );

    final payload = _encode(
      utf8.encode(
        jsonEncode({
          'sub': userId,
          'role': role,
          'tv': tokenVersion,
          'iat': now,
          'exp': now + tokenLifetime.inSeconds,
        }),
      ),
    );

    final signature = _encode(_sign('$header.$payload'));

    return '$header.$payload.$signature';
  }

  /// Returns the claims of a valid, unexpired token, otherwise null.
  ///
  /// The role in a token is only a hint: the middleware re-reads the account
  /// from the database on every request and uses that role instead.
  AuthUser? verifyToken(String token) {
    try {
      final parts = token.split('.');

      if (parts.length != 3) {
        return null;
      }

      // Only accept the algorithm this server signs with.
      final header = jsonDecode(utf8.decode(_decode(parts[0])));

      if (header is! Map || header['alg'] != 'HS256') {
        return null;
      }

      final expected = _sign('${parts[0]}.${parts[1]}');

      if (!constantTimeEquals(_decode(parts[2]), expected)) {
        return null;
      }

      final payload = jsonDecode(utf8.decode(_decode(parts[1])));

      if (payload is! Map) {
        return null;
      }

      final expiresAt = payload['exp'];
      final userId = payload['sub'];
      final role = payload['role'];
      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

      if (expiresAt is! int || expiresAt <= now) {
        return null;
      }

      if (userId is! String || userId.isEmpty || role is! String) {
        return null;
      }

      final tokenVersion = payload['tv'];

      return AuthUser(
        id: userId,
        role: role,
        tokenVersion: tokenVersion is int ? tokenVersion : 0,
      );
    } catch (_) {
      return null;
    }
  }
}
