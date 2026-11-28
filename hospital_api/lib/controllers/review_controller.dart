import 'dart:convert';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';

/// Patients rate a doctor after a completed appointment.
///
/// One review per appointment. Every change recalculates the doctor's
/// `rating` (average, one decimal) and `reviewCount` in `doctors`.
class ReviewController {
  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-fA-F]{24}$');
  static const int _maxCommentLength = 1000;

  final Db db;

  ReviewController(this.db);

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>?> _readBody(Request request) async {
    try {
      final decoded = jsonDecode(await request.readAsString());

      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// A whole number from 1 to 5, or null.
  int? _parseRating(Object? value) {
    if (value is num && value == value.roundToDouble()) {
      final rating = value.toInt();

      return rating >= 1 && rating <= 5 ? rating : null;
    }

    return null;
  }

  String _idText(Object? id) => id is ObjectId ? id.oid : id.toString();

  bool _isDuplicateKey(Object error) {
    final text = error.toString().toLowerCase();

    return text.contains('e11000') || text.contains('duplicate key');
  }

  /// Only the first name is shown publicly.
  String _publicName(Object? fullName) {
    final text = fullName?.toString().trim() ?? '';

    return text.isEmpty ? 'Patient' : text.split(RegExp(r'\s+')).first;
  }

  Map<String, dynamic> _reviewJson(Map<String, dynamic> review) {
    return {
      'id': _idText(review['_id']),
      'appointmentId': review['appointmentId'],
      'doctorId': _idText(review['doctorId']),
      'doctorName': review['doctorName'],
      'patientName': review['patientName'],
      'rating': review['rating'],
      'comment': review['comment'] ?? '',
      'createdAt': review['createdAt'],
      'updatedAt': review['updatedAt'],
    };
  }

  /// Older reviews may store doctorId as an ObjectId, newer ones as text.
  SelectorBuilder _byDoctor(String doctorId) {
    return where.oneFrom('doctorId', [
      doctorId,
      if (_objectIdPattern.hasMatch(doctorId)) ObjectId.fromHexString(doctorId),
    ]);
  }

  /// Recalculates the doctor's average rating and review count.
  Future<Map<String, dynamic>> _refreshDoctorRating(String doctorId) async {
    final reviews = await db
        .collection('reviews')
        .find(_byDoctor(doctorId).fields(['rating']))
        .toList();

    final ratings = reviews.map((r) => r['rating']).whereType<num>().toList();
    final count = ratings.length;
    final average = count == 0
        ? 0.0
        : double.parse(
            (ratings.reduce((a, b) => a + b) / count).toStringAsFixed(1),
          );

    if (_objectIdPattern.hasMatch(doctorId)) {
      await db.collection('doctors').updateOne(
        where.eq('_id', ObjectId.fromHexString(doctorId)),
        modify.set('rating', average).set('reviewCount', count),
      );
    }

    return {'rating': average, 'reviewCount': count};
  }

  // ---------------------------------------------------------------------------
  // Patient
  // ---------------------------------------------------------------------------

  /// POST `/api/appointments/<id>/review`
  /// { "rating": 1-5, "comment"?: "..." }
  Future<Response> createReview(Request request, String id) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    if (user.role != 'patient') {
      return jsonResponse(403, {
        'message': 'Only the patient of this appointment can review it.',
      });
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid appointment ID.'});
      }

      final data = await _readBody(request);

      if (data == null) {
        return jsonResponse(400, {'message': 'Send a JSON object as the body.'});
      }

      final rating = _parseRating(data['rating']);

      if (rating == null) {
        return jsonResponse(400, {
          'message': 'rating must be a whole number from 1 to 5.',
        });
      }

      final comment = data['comment']?.toString().trim() ?? '';

      if (comment.length > _maxCommentLength) {
        return jsonResponse(400, {
          'message': 'comment can be at most $_maxCommentLength characters.',
        });
      }

      final appointment = await db.collection('appointments').findOne(
        where.eq('_id', ObjectId.fromHexString(id)),
      );

      // Someone else's appointment looks the same as a missing one.
      if (appointment == null || appointment['patientId'] != user.id) {
        return jsonResponse(404, {'message': 'Appointment not found.'});
      }

      if (appointment['status'] != 'completed') {
        return jsonResponse(409, {
          'message': 'You can review an appointment after the doctor has '
              'marked it as completed.',
        });
      }

      final reviews = db.collection('reviews');

      if (await reviews.findOne(where.eq('appointmentId', id)) != null) {
        return jsonResponse(409, {
          'message': 'You already reviewed this appointment. '
              'Use PATCH /api/reviews/<id> to change it.',
        });
      }

      final patient = await db.collection('users').findOne(
        where.eq('_id', ObjectId.fromHexString(user.id)),
      );

      final doctorId = appointment['doctorId'].toString();

      final review = <String, dynamic>{
        '_id': ObjectId(),
        'appointmentId': id,
        'doctorId': doctorId,
        'doctorName': appointment['doctorName'],
        'patientId': user.id,
        'patientName': _publicName(patient?['fullName']),
        'rating': rating,
        'comment': comment,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      };

      final inserted = await reviews.insertOne(review);

      // The unique index on appointmentId refuses a second review sent at
      // the same moment.
      if (!inserted.isSuccess) {
        return jsonResponse(409, {
          'message': 'You already reviewed this appointment.',
        });
      }

      final doctor = await _refreshDoctorRating(doctorId);

      return jsonResponse(201, {
        'message': 'Thank you for your review.',
        'review': _reviewJson(review),
        'doctor': doctor,
      });
    } catch (e) {
      if (_isDuplicateKey(e)) {
        return jsonResponse(409, {
          'message': 'You already reviewed this appointment.',
        });
      }

      print('Create review error: $e');

      return jsonResponse(500, {'message': 'Failed to save the review.'});
    }
  }

  /// PATCH `/api/reviews/<id>`
  /// Any of { "rating", "comment" }. Only the patient who wrote it.
  Future<Response> updateReview(Request request, String id) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid review ID.'});
      }

      final data = await _readBody(request);

      if (data == null) {
        return jsonResponse(400, {'message': 'Send a JSON object as the body.'});
      }

      final update = modify;
      var changed = false;

      if (data.containsKey('rating')) {
        final rating = _parseRating(data['rating']);

        if (rating == null) {
          return jsonResponse(400, {
            'message': 'rating must be a whole number from 1 to 5.',
          });
        }

        update.set('rating', rating);
        changed = true;
      }

      if (data.containsKey('comment')) {
        final comment = data['comment']?.toString().trim() ?? '';

        if (comment.length > _maxCommentLength) {
          return jsonResponse(400, {
            'message': 'comment can be at most $_maxCommentLength characters.',
          });
        }

        update.set('comment', comment);
        changed = true;
      }

      if (!changed) {
        return jsonResponse(400, {'message': 'Send rating or comment.'});
      }

      final reviews = db.collection('reviews');
      final selector = where.eq('_id', ObjectId.fromHexString(id));
      final review = await reviews.findOne(selector);

      if (review == null || review['patientId'] != user.id) {
        return jsonResponse(404, {'message': 'Review not found.'});
      }

      update.set('updatedAt', DateTime.now().toUtc().toIso8601String());

      await reviews.updateOne(selector, update);

      final doctor = await _refreshDoctorRating(_idText(review['doctorId']));
      final saved = await reviews.findOne(selector);

      return jsonResponse(200, {
        'message': 'Review updated.',
        'review': _reviewJson(saved!),
        'doctor': doctor,
      });
    } catch (e) {
      print('Update review error: $e');

      return jsonResponse(500, {'message': 'Failed to update the review.'});
    }
  }

  /// GET /api/reviews/mine
  /// The logged-in patient's reviews, so the app knows which appointments
  /// already have one.
  Future<Response> myReviews(Request request) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      final selector = where
          .eq('patientId', user.id)
          .sortBy('createdAt', descending: true);

      final reviews = await db.collection('reviews').find(selector).toList();

      return jsonResponse(200, {
        'count': reviews.length,
        'reviews': reviews.map(_reviewJson).toList(),
      });
    } catch (e) {
      print('My reviews error: $e');

      return jsonResponse(500, {'message': 'Failed to load your reviews.'});
    }
  }

  // ---------------------------------------------------------------------------
  // Public
  // ---------------------------------------------------------------------------

  /// GET `/api/doctors/<id>/reviews?limit=20&skip=0`  (no login needed)
  Future<Response> doctorReviews(Request request, String id) async {
    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid doctor ID.'});
      }

      final doctor = await db.collection('doctors').findOne(
        where.eq('_id', ObjectId.fromHexString(id)),
      );

      if (doctor == null) {
        return jsonResponse(404, {'message': 'Doctor not found.'});
      }

      final query = request.url.queryParameters;
      final limit = (int.tryParse(query['limit'] ?? '') ?? 20).clamp(1, 100);
      final skip = (int.tryParse(query['skip'] ?? '') ?? 0).clamp(0, 1000000);

      final reviews = db.collection('reviews');
      final total = await reviews.count(_byDoctor(id));

      final page = await reviews
          .find(_byDoctor(id)
              .sortBy('createdAt', descending: true)
              .skip(skip)
              .limit(limit))
          .toList();

      return jsonResponse(200, {
        'doctorId': id,
        'doctorName': doctor['name'],
        'rating': doctor['rating'] ?? 0,
        'reviewCount': doctor['reviewCount'] ?? 0,
        'total': total,
        // The public list shows only the patient's first name.
        'reviews': page.map((review) {
          final json = _reviewJson(review);

          json.remove('appointmentId');

          return json;
        }).toList(),
      });
    } catch (e) {
      print('Doctor reviews error: $e');

      return jsonResponse(500, {'message': 'Failed to load reviews.'});
    }
  }

  // ---------------------------------------------------------------------------
  // Admin
  // ---------------------------------------------------------------------------

  /// DELETE `/api/admin/reviews/<id>`  (for abusive or fake reviews)
  Future<Response> deleteReview(Request request, String id) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid review ID.'});
      }

      final reviews = db.collection('reviews');
      final selector = where.eq('_id', ObjectId.fromHexString(id));
      final review = await reviews.findOne(selector);

      if (review == null) {
        return jsonResponse(404, {'message': 'Review not found.'});
      }

      await reviews.deleteOne(selector);

      final doctor = await _refreshDoctorRating(_idText(review['doctorId']));

      return jsonResponse(200, {
        'message': 'Review deleted.',
        'doctor': doctor,
      });
    } catch (e) {
      print('Delete review error: $e');

      return jsonResponse(500, {'message': 'Failed to delete the review.'});
    }
  }
}
