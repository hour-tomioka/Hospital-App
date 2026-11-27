
import 'package:shelf_router/shelf_router.dart';

import '../controllers/appointment_controller.dart';

void registerAppointmentRoutes(
  Router router,
  AppointmentController controller,
) {
  // POST: Create an appointment
  router.post('/api/appointments', controller.createAppointment);

  // PATCH: Reschedule an appointment
  router.patch(
    '/api/appointments/<id>/reschedule',
    controller.rescheduleAppointment,
  );

  // PATCH: Cancel an appointment
  router.patch(
    '/api/appointments/<id>/cancel',
    controller.cancelAppointment,
  );

  // GET: Get appointments for a patient
  router.get(
    '/api/appointments/<userId>',
    controller.getAppointmentsForPatient,
  );
}
