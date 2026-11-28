import 'package:hospital_api/config/database.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Makes the doctor name copied into schedules and appointments match the
/// name in the `doctors` collection, which is the one that counts.
///
///   dart run bin/sync_doctor_names.dart          (only shows what is wrong)
///   dart run bin/sync_doctor_names.dart --apply  (fixes it)
///
/// If the name in `doctors` is the wrong one, rename the doctor first with
/// PATCH `/api/admin/doctors/<id>` and then run this script.
///
/// Schedules or appointments that point to a doctor that no longer exists are
/// only listed. Nothing is deleted.
Future<void> main(List<String> args) async {
  final apply = args.contains('--apply');
  final db = await connectDatabase();

  try {
    final names = <String, String>{};

    await for (final doctor in db.collection('doctors').find()) {
      final id = doctor['_id'];

      if (id is ObjectId) {
        names[id.oid] = doctor['name']?.toString() ?? '';
      }
    }

    print('Doctors found: ${names.length}');
    print('');

    var wrong = 0;
    var missing = 0;

    for (final collectionName in ['doctor_schedules', 'appointments']) {
      final collection = db.collection(collectionName);
      final documents = await collection.find().toList();

      print('== $collectionName (${documents.length} documents) ==');

      for (final document in documents) {
        final rawId = document['doctorId'];
        final doctorId = rawId is ObjectId ? rawId.oid : rawId?.toString();
        final label = _label(collectionName, document);

        if (doctorId == null || !names.containsKey(doctorId)) {
          missing++;
          print('  No such doctor ($doctorId): $label');
          continue;
        }

        final correct = names[doctorId]!;
        final current = document['doctorName']?.toString();

        if (current == correct) {
          continue;
        }

        wrong++;
        print('  "$current" -> "$correct": $label');

        if (apply) {
          await collection.updateOne(
            where.eq('_id', document['_id']),
            modify.set('doctorName', correct),
          );
        }
      }

      print('');
    }

    if (wrong == 0) {
      print('All doctor names already match.');
    } else if (apply) {
      print('Fixed $wrong doctor name(s).');
    } else {
      print('$wrong doctor name(s) differ. Run again with --apply to fix them.');
    }

    if (missing > 0) {
      print('$missing document(s) point to a doctor that does not exist. '
          'Check them in Compass; this script does not delete anything.');
    }
  } finally {
    await db.close();
  }
}

String _label(String collectionName, Map<String, dynamic> document) {
  final id = document['_id'] is ObjectId
      ? (document['_id'] as ObjectId).oid
      : document['_id'].toString();

  if (collectionName == 'doctor_schedules') {
    return 'schedule $id (${document['day']})';
  }

  return 'appointment $id (${document['date']} ${document['time']}, '
      '${document['status']})';
}
