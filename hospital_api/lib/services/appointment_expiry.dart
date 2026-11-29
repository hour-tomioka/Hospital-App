import 'dart:async';

import 'package:dotenv/dotenv.dart';
import 'package:mongo_dart/mongo_dart.dart';

import 'package:hospital_api/services/notification_service.dart';

/// Frees the time slot of appointments that were never paid.
///
/// A new appointment must be paid within [deadline]. After that it becomes
/// `expired`, its `slotKey` is removed (so someone else can book the time)
/// and its pending payment is marked `expired`.
///
/// An appointment is not expired while its last QR code is still valid, so a
/// patient who is paying at the deadline is not cut off.
///
/// If a payment still arrives for an expired appointment, the payment
/// controller keeps the money flagged `needsRefund`.
class AppointmentExpiry {
  static const int defaultMinutes = 15;

  final Db db;
  final Duration deadline;

  Timer? _timer;
  bool _running = false;

  late final NotificationService _notify = NotificationService(db);

  AppointmentExpiry(this.db, {this.deadline = const Duration(minutes: 15)});

  /// Reads PAYMENT_DEADLINE_MINUTES (default 15) from .env or the environment.
  factory AppointmentExpiry.fromEnv(Db db) {
    final env = DotEnv(includePlatformEnvironment: true)..load();
    final minutes = int.tryParse(env['PAYMENT_DEADLINE_MINUTES']?.trim() ?? '');

    return AppointmentExpiry(
      db,
      deadline: Duration(
        minutes: minutes != null && minutes >= 1 ? minutes : defaultMinutes,
      ),
    );
  }

  /// The moment by which an appointment booked at [from] must be paid.
  String payByFrom(DateTime from) {
    return from.toUtc().add(deadline).toIso8601String();
  }

  /// Runs [expireOverdue] every minute. Also runs once right away.
  void start() {
    _timer?.cancel();

    unawaited(_safeSweep());

    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _safeSweep());
  }

  void stop() => _timer?.cancel();

  Future<void> _safeSweep() async {
    // Skip a run if the previous one is still going.
    if (_running) {
      return;
    }

    _running = true;

    try {
      final count = await expireOverdue();

      if (count > 0) {
        print('Expired $count unpaid appointment(s).');
      }
    } catch (e) {
      print('Appointment expiry error: $e');
    } finally {
      _running = false;
    }
  }

  DateTime? _parse(Object? value) {
    if (value is DateTime) {
      return value.toUtc();
    }

    return DateTime.tryParse(value?.toString() ?? '')?.toUtc();
  }

  /// Expires unpaid appointments that are past their deadline and returns how
  /// many were expired.
  ///
  /// With no arguments every overdue appointment is checked. [appointmentId]
  /// or [doctorId] + [date] + [time] narrow it to one appointment or one slot.
  Future<int> expireOverdue({
    ObjectId? appointmentId,
    String? doctorId,
    String? date,
    String? time,
  }) async {
    final appointments = db.collection('appointments');
    final payments = db.collection('payments');

    var selector = where.eq('status', 'pending_payment');

    if (appointmentId != null) {
      selector = selector.eq('_id', appointmentId);
    }

    if (doctorId != null) {
      selector = selector.eq('doctorId', doctorId);
    }

    if (date != null) {
      selector = selector.eq('date', date);
    }

    if (time != null) {
      selector = selector.eq('time', time);
    }

    final candidates = await appointments.find(selector).toList();
    final now = DateTime.now().toUtc();
    var expired = 0;

    for (final appointment in candidates) {
      // Appointments made before this feature have no payBy: count from the
      // time they were created.
      final payBy =
          _parse(appointment['payBy']) ??
          _parse(appointment['createdAt'])?.add(deadline);

      if (payBy == null || payBy.isAfter(now)) {
        continue;
      }

      final payment = await payments.findOne(
        where.eq('appointmentId', appointment['_id']),
      );

      // Leave it alone while a QR the patient may be paying is still valid.
      final qrExpiresAt = _parse(payment?['qrExpiresAt']);

      if (qrExpiresAt != null && qrExpiresAt.isAfter(now)) {
        continue;
      }

      final stamp = now.toIso8601String();

      // Only wins if the appointment is still waiting for payment.
      final update = await appointments.updateOne(
        where.eq('_id', appointment['_id']).eq('status', 'pending_payment'),
        modify
            .set('status', 'expired')
            .set('expiredAt', stamp)
            .set('updatedAt', stamp)
            .unset('slotKey'),
      );

      if (update.nMatched == 0) {
        continue;
      }

      await payments.updateOne(
        where.eq('appointmentId', appointment['_id']).eq('status', 'pending'),
        modify.set('status', 'expired').set('expiredAt', stamp),
      );

      await _notify.toPatient(
        appointment,
        type: 'appointment_expired',
        title: 'Booking expired',
        message: 'Your booking with ${_notify.describe(appointment)} was not '
            'paid in time, so the time was released. You can book again.',
      );

      expired++;
    }

    return expired;
  }
}
