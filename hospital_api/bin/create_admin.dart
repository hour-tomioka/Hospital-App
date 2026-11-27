import 'dart:io';

import 'package:hospital_api/config/database.dart';
import 'package:hospital_api/services/auth_service.dart';
import 'package:hospital_api/services/password_hasher.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Creates the first admin (or makes an existing account an admin).
///
///   dart run bin/create_admin.dart you@example.com "Your Full Name"
///
/// Run it on the machine that has your .env. The password is typed when the
/// script asks for it, so it never appears in your shell history.
///
/// If the email already belongs to an account, that account becomes an admin
/// and keeps its password.
Future<void> main(List<String> args) async {
  if (args.isEmpty || args.length > 2) {
    print('Usage: dart run bin/create_admin.dart <email> ["Full Name"]');
    exit(64);
  }

  final email = args[0].trim().toLowerCase();
  final fullName = args.length > 1 ? args[1].trim() : 'Administrator';

  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
    print('That does not look like an email address: $email');
    exit(64);
  }

  final authService = AuthService.fromEnv();
  final db = await connectDatabase();

  try {
    final users = db.collection('users');
    final existing = await users.findOne(where.eq('email', email));

    if (existing != null) {
      if (existing['role'] == 'admin') {
        print('$email is already an admin. Nothing changed.');
        return;
      }

      await users.updateOne(
        where.eq('_id', existing['_id']),
        // Raising tokenVersion also ends the account's old sessions.
        modify.set('role', 'admin').inc('tokenVersion', 1),
      );

      print('$email was a ${existing['role']}. It is now an admin.');
      print('Its password is unchanged. Log in again to get an admin token.');
      return;
    }

    final password = _askPassword();

    if (password.length < 8 || password.length > 128) {
      print('Password must be 8 to 128 characters long. Nothing was created.');
      exit(64);
    }

    await users.insertOne({
      '_id': ObjectId(),
      'fullName': fullName,
      'email': email,
      'phone': '',
      'passwordHash': await hashPassword(
        password,
        iterations: authService.passwordIterations,
      ),
      'role': 'admin',
      'tokenVersion': 0,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    });

    print('Admin created: $email');
  } finally {
    await db.close();
  }
}

/// Reads a password without showing it. Falls back to a visible prompt when
/// the input is not a terminal.
String _askPassword() {
  stdout.write('Password for the new admin (8+ characters): ');

  try {
    stdin.echoMode = false;
    final password = stdin.readLineSync() ?? '';
    stdin.echoMode = true;
    stdout.writeln();

    return password;
  } on StdinException {
    return stdin.readLineSync() ?? '';
  }
}
