import 'package:shelf_router/shelf_router.dart';

import '../controllers/admin_controller.dart';

/// All admin routes need an admin token (checked inside each handler).
void registerAdminRoutes(Router router, AdminController controller) {
  // POST: Add a doctor.  PATCH: change a doctor's details.
  router.post('/api/admin/doctors', controller.createDoctor);
  router.patch('/api/admin/doctors/<id>', controller.updateDoctor);

  // PUT: Create or replace a doctor's schedule for one weekday.
  // DELETE: Remove that weekday.
  router.put('/api/admin/doctors/<id>/schedule/<day>', controller.setSchedule);
  router.delete(
    '/api/admin/doctors/<id>/schedule/<day>',
    controller.deleteSchedule,
  );

  // POST: Give a doctor a login.  POST: create another admin.
  router.post('/api/admin/doctor-accounts', controller.createDoctorAccount);
  router.post('/api/admin/admins', controller.createAdminAccount);

  // GET: List accounts (optional ?role=doctor).
  router.get('/api/admin/users', controller.listUsers);

  // PATCH: Disable or enable an account.
  router.patch('/api/admin/users/<id>/disabled', controller.setDisabled);

  // GET: Payments waiting for a manual refund.
  // PATCH: Mark one as refunded after the money was sent back.
  router.get('/api/admin/refunds', controller.listRefunds);
  router.patch('/api/admin/refunds/<id>/refunded', controller.markRefunded);

  // GET: All appointments (?doctorId=&patientId=&date=&status=&limit=&skip=)
  router.get('/api/admin/appointments', controller.listAppointments);
}
