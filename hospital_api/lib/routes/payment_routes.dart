import 'package:shelf_router/shelf_router.dart';
import 'package:hospital_api/controllers/payment_controller.dart';

void registerPaymentRoutes(Router router, PaymentController controller) {
  // Generate a KHQR for an appointment (needs a login token).
  router.post('/api/payments/generate-qr', controller.generateQr);

  // Payment status; asks CutLuy if still pending (needs a login token).
  router.get(
    '/api/payments/status/<appointmentId>',
    controller.getPaymentStatus,
  );

  // Webhook called by CutLuy (no token; verified by its signature).
  router.post('/api/payments/callback', controller.handleWebhook);
}
