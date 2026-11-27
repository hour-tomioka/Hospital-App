
import 'package:shelf_router/shelf_router.dart';

import '../controllers/patient_controller.dart';

void registerPatientRoutes(
  Router router,
  PatientController controller,
) {
  // POST: Register a new patient
  router.post(
    '/api/patients/register',
    controller.registerPatient,
  );
}
