
import 'package:shelf_router/shelf_router.dart';

import '../controllers/doctor_controller.dart';
import '../controllers/doctor_portal_controller.dart';

void registerDoctorRoutes(
  Router router,
  DoctorController controller,
) {
  // GET: Get all doctors
  router.get('/api/doctors', controller.getAllDoctors);

  // GET: Get doctor by ID
  router.get('/api/doctors/<id>', controller.getDoctorById);

  // GET: Get doctor schedule
  router.get(
    '/api/doctors/<id>/schedule',
    controller.getDoctorSchedule,
  );

  // GET: Times still open on one date (?date=YYYY-MM-DD)
  router.get(
    '/api/doctors/<id>/slots',
    controller.getAvailableSlots,
  );
}

// Doctor-facing routes (a doctor's own login). Kept in this file so all the
// doctor URLs are together. The handlers check the role themselves.
void registerDoctorPortalRoutes(
  Router router,
  DoctorPortalController controller,
) {
  // GET: My appointments (?date=YYYY-MM-DD&status=confirmed|all|...)
  router.get('/api/doctor/appointments', controller.myAppointments);

  // PATCH: Mark one of my paid appointments as completed.
  router.patch(
    '/api/doctor/appointments/<id>/complete',
    controller.completeAppointment,
  );

  // GET: My weekly schedule.  PUT: set one weekday.  DELETE: remove one.
  router.get('/api/doctor/schedule', controller.mySchedule);
  router.put('/api/doctor/schedule/<day>', controller.setMySchedule);
  router.delete('/api/doctor/schedule/<day>', controller.deleteMySchedule);
}
