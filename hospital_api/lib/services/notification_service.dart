import 'package:mongo_dart/mongo_dart.dart';

/// Saves in-app notifications in the `notifications` collection.
///
/// Every method catches its own errors: a notification that cannot be saved
/// is logged and never makes the booking, payment or cancel fail.
class NotificationService {
  final Db db;

  NotificationService(this.db);

  String? _idText(Object? id) {
    if (id == null) {
      return null;
    }

    return id is ObjectId ? id.oid : id.toString();
  }

  /// "Dr. Test Doctor on 2026-12-03 at 10:00"
  String describe(Map<String, dynamic> appointment) {
    final doctor = appointment['doctorName'] ?? 'your doctor';

    return '$doctor on ${appointment['date']} at ${appointment['time']}';
  }

  /// Sends one notification to one account.
  Future<void> send({
    required Object? userId,
    required String type,
    required String title,
    required String message,
    Object? appointmentId,
  }) async {
    final user = _idText(userId);

    if (user == null || user.isEmpty) {
      return;
    }

    try {
      await db.collection('notifications').insertOne({
        'userId': user,
        'type': type,
        'title': title,
        'message': message,
        'appointmentId': ?_idText(appointmentId),
        'read': false,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      });
    } catch (e) {
      print('Notification error ($type): $e');
    }
  }

  /// Sends to the patient of [appointment].
  Future<void> toPatient(
    Map<String, dynamic> appointment, {
    required String type,
    required String title,
    required String message,
  }) {
    return send(
      userId: appointment['patientId'],
      type: type,
      title: title,
      message: message,
      appointmentId: appointment['_id'],
    );
  }

  /// Sends to the doctor's login account, if the doctor has one.
  Future<void> toDoctor(
    Map<String, dynamic> appointment, {
    required String type,
    required String title,
    required String message,
  }) async {
    try {
      final doctorId = _idText(appointment['doctorId']);

      if (doctorId == null) {
        return;
      }

      final account = await db.collection('users').findOne(
        where.eq('doctorId', doctorId).eq('role', 'doctor'),
      );

      if (account == null) {
        return;
      }

      await send(
        userId: account['_id'],
        type: type,
        title: title,
        message: message,
        appointmentId: appointment['_id'],
      );
    } catch (e) {
      print('Notification error ($type): $e');
    }
  }
}
