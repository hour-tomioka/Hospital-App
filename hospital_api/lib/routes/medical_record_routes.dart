import 'package:shelf_router/shelf_router.dart';

import '../controllers/medical_record_controller.dart';

/// Every route needs a login. The handlers check who may see what.
void registerMedicalRecordRoutes(
  Router router,
  MedicalRecordController controller,
) {
  // Doctor: write a record for one of my appointments, change it later,
  // and list the records I wrote (?patientId= to filter).
  router.post(
    '/api/doctor/appointments/<id>/medical-record',
    controller.create,
  );
  router.patch('/api/doctor/medical-records/<id>', controller.update);
  router.get('/api/doctor/medical-records', controller.doctorRecords);

  // Patient: my records.
  router.get('/api/medical-records/mine', controller.myRecords);

  // Patient, the doctor who wrote it, or an admin: one record.
  router.get('/api/medical-records/<id>', controller.getOne);
  router.get(
    '/api/appointments/<id>/medical-record',
    controller.forAppointment,
  );
}
