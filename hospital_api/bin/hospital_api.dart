import 'dart:convert';
import 'dart:io';

import 'package:hospital_api/controllers/doctor_controller.dart';
import 'package:hospital_api/controllers/doctor_portal_controller.dart';
import 'package:hospital_api/routes/doctor_routes.dart';

import 'package:hospital_api/controllers/admin_controller.dart';
import 'package:hospital_api/routes/admin_routes.dart';

import 'package:hospital_api/controllers/appointment_controller.dart';
import 'package:hospital_api/routes/appointment_routes.dart';

import 'package:hospital_api/controllers/patient_controller.dart';
import 'package:hospital_api/routes/patient_routes.dart';

import 'package:hospital_api/controllers/review_controller.dart';
import 'package:hospital_api/routes/review_routes.dart';

import 'package:hospital_api/controllers/notification_controller.dart';
import 'package:hospital_api/routes/notification_routes.dart';

import 'package:hospital_api/controllers/medical_record_controller.dart';
import 'package:hospital_api/routes/medical_record_routes.dart';

import 'package:hospital_api/controllers/support_controller.dart';
import 'package:hospital_api/routes/support_routes.dart';

import 'package:hospital_api/controllers/payment_controller.dart';
import 'package:hospital_api/routes/payment_routes.dart';

import 'package:hospital_api/controllers/auth_controller.dart';
import 'package:hospital_api/routes/auth_routes.dart';

import 'package:dotenv/dotenv.dart';
import 'package:hospital_api/config/database.dart';
import 'package:hospital_api/middleware/auth_middleware.dart';
import 'package:hospital_api/services/appointment_expiry.dart';
import 'package:hospital_api/services/auth_service.dart';
import 'package:hospital_api/services/cutluy_service.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

Future<void> main() async {
  try {
    final db = await connectDatabase();

    // Stops the same email being registered twice, even at the same moment.
    try {
      await db.collection('users').createIndex(key: 'email', unique: true);
    } catch (e) {
      print('Warning: could not create the unique email index: $e');
    }

    // One login per doctor, even if two requests arrive at the same moment.
    // Only doctor accounts have a doctorId, so the other users are ignored.
    try {
      await db
          .collection('users')
          .createIndex(key: 'doctorId', unique: true, sparse: true);
    } catch (e) {
      print('Warning: could not create the unique doctorId index: $e');
    }

    // Stops two active appointments taking the same doctor, date and time.
    // Cancelled appointments have no slotKey, so they are not counted.
    try {
      await db
          .collection('appointments')
          .createIndex(key: 'slotKey', unique: true, sparse: true);
    } catch (e) {
      print('Warning: could not create the unique slot index: $e');
    }

    // One review per appointment, even if two requests arrive at once.
    // Older reviews without an appointmentId are ignored.
    try {
      await db
          .collection('reviews')
          .createIndex(key: 'appointmentId', unique: true, sparse: true);
    } catch (e) {
      print('Warning: could not create the unique review index: $e');
    }

    // One medical record per appointment. Older records without an
    // appointmentId are ignored.
    try {
      await db
          .collection('medical_records')
          .createIndex(key: 'appointmentId', unique: true, sparse: true);
    } catch (e) {
      print('Warning: could not create the medical record index: $e');
    }

    // Makes loading the messages of one support request fast.
    try {
      await db.collection('messages').createIndex(
        keys: {'ticketId': 1, 'createdAt': 1},
      );
    } catch (e) {
      print('Warning: could not create the messages index: $e');
    }

    // Makes "my notifications, newest first" fast.
    try {
      await db.collection('notifications').createIndex(
        keys: {'userId': 1, 'createdAt': -1},
      );
    } catch (e) {
      print('Warning: could not create the notifications index: $e');
    }

    // Fails here, at startup, if JWT_SECRET is missing from .env.
    final authService = AuthService.fromEnv();

    // Fails here, at startup, if CUTLUY_API_KEY is missing from .env.
    final cutLuyService = CutLuyService.fromEnv();

    if (!cutLuyService.hasWebhookSecret) {
      print(
        'Warning: CUTLUY_WEBHOOK_SECRET is not set. Webhooks will be refused; '
        'payments are then only confirmed through the status endpoint.',
      );
    }

    // Appointment fee in US dollars (CutLuy only takes USD).
    final env = DotEnv(includePlatformEnvironment: true)..load();
    final configuredFee = double.tryParse(
      env['APPOINTMENT_FEE_USD']?.trim() ?? '',
    );
    final appointmentFeeUsd = configuredFee != null && configuredFee >= 0.01
        ? configuredFee
        : 0.25;

    print('Default appointment fee: $appointmentFeeUsd USD');

    // Unpaid appointments expire after PAYMENT_DEADLINE_MINUTES (default 15).
    final expiry = AppointmentExpiry.fromEnv(db);

    print('Payment deadline: ${expiry.deadline.inMinutes} minutes');

    final router = Router();

    // Auth Controller
    final authController = AuthController(db: db, authService: authService);
    registerAuthRoutes(router, authController);

    // Doctor Controller
    final doctorController = DoctorController(
      db,
      defaultFeeUsd: appointmentFeeUsd,
    );
    registerDoctorRoutes(router, doctorController);

    // What a logged-in doctor can do (/api/doctor/...)
    registerDoctorPortalRoutes(router, DoctorPortalController(db));

    // Admin Controller (/api/admin/...)
    registerAdminRoutes(
      router,
      AdminController(db: db, authService: authService),
    );

    // Appointment Controller
    final appointmentController = AppointmentController(
      db,
      appointmentFeeUsd: appointmentFeeUsd,
      expiry: expiry,
    );
    registerAppointmentRoutes(router, appointmentController);

    // Patient Controller
    final patientController = PatientController(db, authService);
    registerPatientRoutes(router, patientController);

    // Review Controller
    registerReviewRoutes(router, ReviewController(db));

    // Notification Controller
    registerNotificationRoutes(router, NotificationController(db));

    // Medical Record Controller
    registerMedicalRecordRoutes(router, MedicalRecordController(db));

    // Support Controller
    registerSupportRoutes(router, SupportController(db));

    // Payment Controller
    final paymentController = PaymentController(
      db: db,
      cutLuy: cutLuyService,
      expiry: expiry,
    );
    registerPaymentRoutes(router, paymentController);

    // Test API
    router.get('/api/test', (Request request) {
      return Response.ok(
        jsonEncode({'message': 'Hospital Appointment API is working!'}),
        headers: {HttpHeaders.contentTypeHeader: 'application/json'},
      );
    });

    // Every route needs a login token, except the public ones listed in
    // lib/middleware/auth_middleware.dart.
    final handler = const Pipeline()
        .addMiddleware(logRequests())
        .addMiddleware(authMiddleware(authService, db))
        .addHandler(router.call);

    final server = await shelf_io.serve(handler, InternetAddress.anyIPv4, 8080);

    print('Hospital API running at http://localhost:${server.port}');

    // Starts after the server is up. Runs once now, then every minute.
    expiry.start();
  } catch (e) {
    print('Failed to start API: $e');
  }
}
