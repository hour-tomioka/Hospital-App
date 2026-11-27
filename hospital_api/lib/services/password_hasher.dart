import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart' as pc;

/// Password hashing with PBKDF2-HMAC-SHA256.
///
/// Stored format (everything needed to verify is inside the string):
///   `pbkdf2_sha256$<iterations>$<salt base64>$<hash base64>`
///
/// The work runs in a background isolate so a login does not freeze the
/// server for other requests.

const int defaultPasswordIterations = 600000;

const String _scheme = 'pbkdf2_sha256';
const int _saltLength = 16;
const int _keyLength = 32;

Uint8List _derive(String password, Uint8List salt, int iterations) {
  final derivator = pc.PBKDF2KeyDerivator(pc.HMac(pc.SHA256Digest(), 64))
    ..init(pc.Pbkdf2Parameters(salt, iterations, _keyLength));

  return derivator.process(Uint8List.fromList(utf8.encode(password)));
}

// Kept in its own function so the closure sent to the isolate only captures
// these three sendable values.
Future<Uint8List> _deriveInBackground(
  String password,
  Uint8List salt,
  int iterations,
) {
  return Isolate.run(() => _derive(password, salt, iterations));
}

Uint8List _randomSalt() {
  final random = Random.secure();

  return Uint8List.fromList(
    List<int>.generate(_saltLength, (_) => random.nextInt(256)),
  );
}

/// Compare two byte lists without stopping at the first difference.
bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }

  var difference = 0;

  for (var i = 0; i < a.length; i++) {
    difference |= a[i] ^ b[i];
  }

  return difference == 0;
}

/// Hash a password for storage. Never store the password itself.
Future<String> hashPassword(
  String password, {
  int iterations = defaultPasswordIterations,
}) async {
  final salt = _randomSalt();
  final key = await _deriveInBackground(password, salt, iterations);

  return [
    _scheme,
    iterations.toString(),
    base64Encode(salt),
    base64Encode(key),
  ].join(r'$');
}

/// Check a password against a stored hash. Returns false for any bad input.
Future<bool> verifyPassword(String password, String storedHash) async {
  try {
    final parts = storedHash.split(r'$');

    if (parts.length != 4 || parts[0] != _scheme) {
      return false;
    }

    final iterations = int.tryParse(parts[1]);

    if (iterations == null || iterations < 1 || iterations > 5000000) {
      return false;
    }

    final salt = Uint8List.fromList(base64Decode(parts[2]));
    final expected = base64Decode(parts[3]);

    if (expected.length != _keyLength) {
      return false;
    }

    final actual = await _deriveInBackground(password, salt, iterations);

    return constantTimeEquals(actual, expected);
  } catch (_) {
    return false;
  }
}
