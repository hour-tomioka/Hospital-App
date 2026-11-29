import 'dart:convert';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';
import 'package:hospital_api/services/appointment_expiry.dart';
import 'package:hospital_api/services/cutluy_service.dart';
import 'package:hospital_api/services/notification_service.dart';

/// Payments through CutLuy (Bakong KHQR, always in USD).
///
/// The previous ABA PayWay version of this file is kept next to it as
/// payment_controller.aba.bak.
class PaymentController {
  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-fA-F]{24}$');

  final Db db;
  final CutLuyService cutLuy;
  final AppointmentExpiry expiry;

  late final NotificationService _notify = NotificationService(db);

  PaymentController({
    required this.db,
    required this.cutLuy,
    required this.expiry,
  });

  static const String _expiredMessage =
      'This appointment expired because it was not paid in time. '
      'Book a new appointment.';

  // ---------------------------------------------------------------------------
  // Generate a KHQR
  // ---------------------------------------------------------------------------

  /// POST /api/payments/generate-qr  { "appointmentId": "..." }
  ///
  /// Creates a CutLuy payment for the appointment and returns its QR.
  /// A QR lasts about 5 minutes. While the last one is still valid it is
  /// returned again instead of creating a new one. Every CutLuy payment ID is
  /// kept in the payment's `attempts` list, so paying an older QR still works.
  Future<Response> generateQr(Request request) async {
    try {
      final decoded = jsonDecode(await request.readAsString());

      if (decoded is! Map<String, dynamic>) {
        return jsonResponse(400, {'message': 'Invalid request body.'});
      }

      final appointmentId = decoded['appointmentId']?.toString();

      if (appointmentId == null || !_objectIdPattern.hasMatch(appointmentId)) {
        return jsonResponse(400, {
          'message': 'A valid appointmentId is required.',
        });
      }

      final objectId = ObjectId.fromHexString(appointmentId);

      final appointment = await db
          .collection('appointments')
          .findOne(where.eq('_id', objectId));

      if (appointment == null) {
        return jsonResponse(404, {'message': 'Appointment not found.'});
      }

      // Only the patient who owns this appointment (or an admin) may pay it.
      final denied = denyUnlessOwner(request, appointment['patientId']);

      if (denied != null) {
        return denied;
      }

      // Past its payment deadline with no QR still valid: expire it now
      // instead of waiting for the next sweep.
      if (appointment['status'] == 'pending_payment' &&
          await expiry.expireOverdue(appointmentId: objectId) > 0) {
        return jsonResponse(409, {'message': _expiredMessage});
      }

      if (appointment['status'] == 'expired') {
        return jsonResponse(409, {'message': _expiredMessage});
      }

      if (appointment['status'] != 'pending_payment') {
        return jsonResponse(409, {
          'message': 'This appointment is not awaiting payment.',
        });
      }

      final payments = db.collection('payments');

      final payment = await payments.findOne(
        where.eq('appointmentId', objectId),
      );

      if (payment == null) {
        return jsonResponse(404, {'message': 'Payment record not found.'});
      }

      if (payment['status'] != 'pending') {
        return jsonResponse(409, {'message': 'This payment is not pending.'});
      }

      final currency = payment['currency']?.toString().toUpperCase();

      if (currency != CutLuyService.currency) {
        return jsonResponse(409, {
          'message': 'This appointment was created with a $currency fee, '
              'before payments moved to USD. Book a new appointment.',
        });
      }

      final amount = payment['amount'];

      if (amount is! num || amount < 0.01) {
        return jsonResponse(400, {
          'message': 'Invalid payment amount in database.',
        });
      }

      // Reuse the last QR while it has more than a minute left.
      final existingQr = payment['qrString']?.toString() ?? '';
      final existingExpiry = DateTime.tryParse(
        payment['qrExpiresAt']?.toString() ?? '',
      );

      if (existingQr.isNotEmpty &&
          existingExpiry != null &&
          existingExpiry.isAfter(
            DateTime.now().toUtc().add(const Duration(minutes: 1)),
          )) {
        return jsonResponse(200, {
          'message': 'KHQR is still valid.',
          'paymentId': payment['cutluyPaymentId'],
          'qrString': existingQr,
          'qrImageUrl': cutLuy.qrImageUrl(existingQr),
          'checkoutUrl': payment['checkoutUrl'],
          'expiresAt': payment['qrExpiresAt'],
          'amount': amount,
          'currency': currency,
          'paymentStatus': 'pending',
        });
      }

      final remote = await cutLuy.createPayment(
        amountUsd: amount.toDouble(),
        referenceId: appointmentId,
        metadata: {
          'appointmentId': appointmentId,
          'patientId': payment['patientId']?.toString(),
        },
      );

      final remoteId = remote['id']?.toString() ?? '';
      final qrString = remote['qr_string']?.toString() ?? '';

      if (remoteId.isEmpty || qrString.isEmpty) {
        return jsonResponse(502, {
          'message': 'CutLuy did not return a QR code.',
        });
      }

      // Remember this attempt BEFORE the QR is handed to the app.
      await payments.updateOne(
        where.eq('_id', payment['_id']),
        modify
            .set('provider', 'cutluy')
            .set('cutluyPaymentId', remoteId)
            .push('attempts', remoteId)
            .set('qrString', qrString)
            .set('checkoutUrl', remote['checkout_url'])
            .set('qrExpiresAt', remote['expires_at'])
            .set('qrGeneratedAt', DateTime.now().toUtc().toIso8601String()),
      );

      return jsonResponse(200, {
        'message': 'KHQR generated successfully.',
        'paymentId': remoteId,
        'qrString': qrString,
        'qrImageUrl': cutLuy.qrImageUrl(qrString),
        'checkoutUrl': remote['checkout_url'],
        'expiresAt': remote['expires_at'],
        'amount': amount,
        'currency': currency,
        'paymentStatus': 'pending',
      });
    } on FormatException {
      return jsonResponse(400, {'message': 'Invalid JSON format.'});
    } on CutLuyException catch (e) {
      print('Generate KHQR rejected: $e');

      return jsonResponse(502, {
        'message': 'CutLuy could not generate the QR code.',
        'providerError': e.code,
        'detail': e.message,
      });
    } catch (e) {
      print('Generate KHQR error: $e');

      return jsonResponse(500, {'message': 'Failed to generate KHQR.'});
    }
  }

  // ---------------------------------------------------------------------------
  // Payment status (asks CutLuy if still pending)
  // ---------------------------------------------------------------------------

  /// GET /api/payments/status/{appointmentId}
  ///
  /// The app can call this every few seconds while the QR is on screen. If
  /// the payment is still pending here, CutLuy is asked directly, so a
  /// payment is confirmed even when the webhook never reached this server.
  Future<Response> getPaymentStatus(
    Request request,
    String appointmentId,
  ) async {
    try {
      if (!_objectIdPattern.hasMatch(appointmentId)) {
        return jsonResponse(400, {'message': 'Invalid appointment ID.'});
      }

      final objectId = ObjectId.fromHexString(appointmentId);
      final payments = db.collection('payments');

      final found = await payments.findOne(where.eq('appointmentId', objectId));

      if (found == null) {
        return jsonResponse(404, {'message': 'Payment record not found.'});
      }

      final denied = denyUnlessOwner(request, found['patientId']);

      if (denied != null) {
        return denied;
      }

      var payment = found;

      if (payment['status'] == 'pending' ||
          payment['status'] == 'cancelled' ||
          payment['status'] == 'expired') {
        final attempts = <String>[
          ...((payment['attempts'] as List?) ?? const []).map(
            (e) => e.toString(),
          ),
        ];

        // Newest first, and never more than a handful of CutLuy calls.
        for (final remoteId in attempts.reversed.take(5)) {
          try {
            final remote = await cutLuy.getPayment(remoteId);

            if (_verificationProblem(payment, remote) == null) {
              await _markPaid(
                payment: payment,
                remoteId: remoteId,
                remote: remote,
              );
              break;
            }
          } catch (_) {
            // Not paid yet, or CutLuy unreachable: try the next attempt.
          }
        }

        payment =
            await payments.findOne(where.eq('_id', payment['_id'])) ?? payment;
      }

      final appointment = await db
          .collection('appointments')
          .findOne(where.eq('_id', objectId));

      return jsonResponse(200, {
        'appointmentId': appointmentId,
        'paymentStatus': payment['status'],
        'appointmentStatus': appointment?['status'],
        'amount': payment['amount'],
        'currency': payment['currency'],
        'needsRefund': payment['needsRefund'] == true,
      });
    } catch (e) {
      print('Get payment status error: $e');

      return jsonResponse(500, {'message': 'Failed to get payment status.'});
    }
  }

  // ---------------------------------------------------------------------------
  // Webhook from CutLuy
  // ---------------------------------------------------------------------------

  /// POST /api/payments/callback
  ///
  /// Called by CutLuy's servers. There is no login token on this route: the
  /// request is trusted only if its X-CutLuy-Signature is valid, and a
  /// payment is marked paid only after CutLuy itself confirms it.
  Future<Response> handleWebhook(Request request) async {
    try {
      // The signature covers the body exactly as received.
      final rawBody = await request.readAsString();

      if (!cutLuy.hasWebhookSecret) {
        print('CutLuy webhook received but CUTLUY_WEBHOOK_SECRET is not set.');

        return jsonResponse(503, {'message': 'Webhook is not configured.'});
      }

      final signatureValid = cutLuy.verifyWebhookSignature(
        signatureHeader: request.headers['x-cutluy-signature'] ?? '',
        rawBody: rawBody,
      );

      if (!signatureValid) {
        return jsonResponse(400, {'message': 'Invalid signature.'});
      }

      final decoded = jsonDecode(rawBody);

      if (decoded is! Map<String, dynamic>) {
        return jsonResponse(400, {'message': 'Invalid webhook payload.'});
      }

      await _logEvent(decoded);

      final type = decoded['type']?.toString();
      final data = decoded['data'];
      final remotePayment = data is Map ? data['payment'] : null;
      final remoteId = remotePayment is Map
          ? remotePayment['id']?.toString() ?? ''
          : '';

      // Scanned, expired and failed events need no action: the payment stays
      // pending here and the patient can generate a new QR.
      if (type != 'payment.completed' || remoteId.isEmpty) {
        return jsonResponse(200, {'message': 'Event received.'});
      }

      final payment = await db.collection('payments').findOne(
        where
            .eq('attempts', remoteId)
            .or(where.eq('cutluyPaymentId', remoteId)),
      );

      // A payment that was not created by this API (the CutLuy account may be
      // used elsewhere too). Answer 200 so CutLuy does not keep retrying.
      if (payment == null) {
        return jsonResponse(200, {'message': 'Payment is not from this API.'});
      }

      if (payment['status'] == 'paid') {
        return jsonResponse(200, {'message': 'Payment already processed.'});
      }

      // Ask CutLuy directly instead of relying on the webhook body.
      Map<String, dynamic> remote;

      try {
        remote = await cutLuy.getPayment(remoteId);
      } on CutLuyException catch (e) {
        print('CutLuy verification failed for $remoteId: $e');

        // A non-2xx answer makes CutLuy deliver the webhook again later.
        return jsonResponse(502, {
          'message': 'Could not verify payment with CutLuy.',
        });
      }

      final problem = _verificationProblem(payment, remote);

      if (problem != null) {
        print('CutLuy payment $remoteId not accepted: $problem');

        return jsonResponse(200, {'message': problem});
      }

      return await _markPaid(
        payment: payment,
        remoteId: remoteId,
        remote: remote,
      );
    } on FormatException {
      return jsonResponse(400, {'message': 'Invalid webhook JSON.'});
    } catch (e) {
      print('CutLuy webhook error: $e');

      return jsonResponse(500, {'message': 'Failed to process webhook.'});
    }
  }

  // ---------------------------------------------------------------------------
  // Shared helpers
  // ---------------------------------------------------------------------------

  /// Keep a copy of every verified webhook for auditing and disputes.
  Future<void> _logEvent(Map<String, dynamic> payload) async {
    try {
      await db.collection('payment_events').insertOne({
        'receivedAt': DateTime.now().toUtc().toIso8601String(),
        'source': 'cutluy_webhook',
        'payload': payload,
      });
    } catch (e) {
      print('Could not store payment event: $e');
    }
  }

  /// Compares CutLuy's own record with ours.
  /// Returns a reason when the payment must not be accepted, otherwise null.
  String? _verificationProblem(Map<String, dynamic> payment, Map remote) {
    if (remote['status']?.toString() != 'paid') {
      return 'Payment is not paid yet.';
    }

    final expectedCurrency = payment['currency']?.toString().toUpperCase();
    final paidCurrency = remote['currency']?.toString().toUpperCase();

    if (expectedCurrency == null || expectedCurrency != paidCurrency) {
      return 'Payment currency does not match.';
    }

    final expectedAmount = payment['amount'];
    final paidAmount = num.tryParse(remote['amount']?.toString() ?? '');

    if (expectedAmount is! num ||
        paidAmount == null ||
        (expectedAmount - paidAmount).abs() > 0.001) {
      return 'Payment amount does not match.';
    }

    // The reference is the appointment ID this payment was created for.
    final reference = remote['reference_id']?.toString();
    final appointmentId = payment['appointmentId'];
    final expectedReference = appointmentId is ObjectId
        ? appointmentId.oid
        : appointmentId?.toString();

    if (reference != null && reference != expectedReference) {
      return 'Payment reference does not match.';
    }

    return null;
  }

  /// Atomically mark a verified payment as paid and confirm the appointment.
  ///
  /// If the appointment is no longer awaiting payment (cancelled or expired
  /// while the patient was paying), the money was still received, so the
  /// payment is flagged `needsRefund` instead of confirming the appointment.
  /// CutLuy has no refund API: refunds are sent by hand.
  Future<Response> _markPaid({
    required Map<String, dynamic> payment,
    required String remoteId,
    required Map remote,
  }) async {
    final payments = db.collection('payments');
    final now = DateTime.now().toUtc().toIso8601String();

    // Only one caller (webhook or status check) can win this update.
    final update = await payments.updateOne(
      where
          .eq('_id', payment['_id'])
          .oneFrom('status', ['pending', 'cancelled', 'expired']),
      modify
          .set('status', 'paid')
          .set('provider', 'cutluy')
          .set('paidCutluyPaymentId', remoteId)
          .set('paidAt', now)
          .set('approvedAt', remote['approved_at']),
    );

    if (update.nMatched == 0) {
      final latest = await payments.findOne(where.eq('_id', payment['_id']));

      if (latest?['status'] == 'paid') {
        return jsonResponse(200, {'message': 'Payment already processed.'});
      }

      return jsonResponse(409, {'message': 'Payment is no longer pending.'});
    }

    final confirm = await db.collection('appointments').updateOne(
      where
          .eq('_id', payment['appointmentId'])
          .eq('status', 'pending_payment'),
      modify.set('status', 'confirmed').set('updatedAt', now),
    );

    if (confirm.nMatched == 0) {
      await payments.updateOne(
        where.eq('_id', payment['_id']),
        modify
            .set('needsRefund', true)
            .set(
              'refundReason',
              'Paid after the appointment was no longer awaiting payment.',
            )
            .set('refundFlaggedAt', now),
      );

      final appointment = await db
          .collection('appointments')
          .findOne(where.eq('_id', payment['appointmentId']));

      if (appointment != null) {
        await _notify.toPatient(
          appointment,
          type: 'refund_pending',
          title: 'Payment received, refund pending',
          message: 'We received your payment for ${_notify.describe(appointment)}, '
              'but this booking was no longer waiting for payment. '
              'The clinic will refund you.',
        );
      }

      return jsonResponse(200, {
        'message': 'Payment received but the appointment is not active. '
            'Flagged for refund.',
        'paymentStatus': 'paid',
        'appointmentStatus': appointment?['status'],
        'needsRefund': true,
      });
    }

    final confirmed = await db
        .collection('appointments')
        .findOne(where.eq('_id', payment['appointmentId']));

    if (confirmed != null) {
      await _notify.toPatient(
        confirmed,
        type: 'appointment_confirmed',
        title: 'Appointment confirmed',
        message: 'Payment received. Your appointment with '
            '${_notify.describe(confirmed)} is confirmed.',
      );

      await _notify.toDoctor(
        confirmed,
        type: 'new_appointment',
        title: 'New appointment',
        message: 'New confirmed appointment on ${confirmed['date']} at '
            '${confirmed['time']}. Reason: ${confirmed['reason'] ?? '-'}.',
      );
    }

    return jsonResponse(200, {
      'message': 'Payment verified and appointment confirmed.',
      'paymentStatus': 'paid',
      'appointmentStatus': 'confirmed',
    });
  }
}
