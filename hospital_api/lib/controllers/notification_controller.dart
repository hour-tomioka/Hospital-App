import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';

/// The logged-in user's own notifications (patients, doctors and admins).
/// Nobody can read or change another user's notifications.
class NotificationController {
  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-fA-F]{24}$');

  final Db db;

  NotificationController(this.db);

  DbCollection get _notifications => db.collection('notifications');

  Map<String, dynamic> _json(Map<String, dynamic> notification) {
    final id = notification['_id'];

    return {
      'id': id is ObjectId ? id.oid : id.toString(),
      'type': notification['type'],
      'title': notification['title'],
      'message': notification['message'],
      'appointmentId': notification['appointmentId'],
      'read': notification['read'] == true,
      'createdAt': notification['createdAt'],
    };
  }

  Future<int> _unreadCount(String userId) {
    return _notifications.count(
      where.eq('userId', userId).ne('read', true),
    );
  }

  /// GET /api/notifications?unread=true&limit=20&skip=0
  /// Newest first. The answer also holds `unreadCount` for a badge.
  Future<Response> list(Request request) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      final query = request.url.queryParameters;
      final unreadOnly = query['unread'] == 'true';
      final limit = (int.tryParse(query['limit'] ?? '') ?? 20).clamp(1, 100);
      final skip = (int.tryParse(query['skip'] ?? '') ?? 0).clamp(0, 1000000);

      SelectorBuilder filter() {
        final selector = where.eq('userId', user.id);

        return unreadOnly ? selector.ne('read', true) : selector;
      }

      final total = await _notifications.count(filter());

      final page = await _notifications
          .find(filter()
              .sortBy('createdAt', descending: true)
              .skip(skip)
              .limit(limit))
          .toList();

      return jsonResponse(200, {
        'unreadCount': await _unreadCount(user.id),
        'total': total,
        'notifications': page.map(_json).toList(),
      });
    } catch (e) {
      print('List notifications error: $e');

      return jsonResponse(500, {'message': 'Failed to load notifications.'});
    }
  }

  /// GET /api/notifications/unread-count
  Future<Response> unreadCount(Request request) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      return jsonResponse(200, {'unreadCount': await _unreadCount(user.id)});
    } catch (e) {
      print('Unread count error: $e');

      return jsonResponse(500, {'message': 'Failed to count notifications.'});
    }
  }

  /// PATCH `/api/notifications/<id>/read`
  Future<Response> markRead(Request request, String id) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid notification ID.'});
      }

      // The userId filter means another user's notification is "not found".
      final update = await _notifications.updateOne(
        where.eq('_id', ObjectId.fromHexString(id)).eq('userId', user.id),
        modify
            .set('read', true)
            .set('readAt', DateTime.now().toUtc().toIso8601String()),
      );

      if (update.nMatched == 0) {
        return jsonResponse(404, {'message': 'Notification not found.'});
      }

      return jsonResponse(200, {
        'message': 'Marked as read.',
        'unreadCount': await _unreadCount(user.id),
      });
    } catch (e) {
      print('Mark read error: $e');

      return jsonResponse(500, {'message': 'Failed to update notification.'});
    }
  }

  /// PATCH /api/notifications/read-all
  Future<Response> markAllRead(Request request) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      final update = await _notifications.updateMany(
        where.eq('userId', user.id).ne('read', true),
        modify
            .set('read', true)
            .set('readAt', DateTime.now().toUtc().toIso8601String()),
      );

      return jsonResponse(200, {
        'message': 'All notifications marked as read.',
        'updated': update.nModified,
        'unreadCount': 0,
      });
    } catch (e) {
      print('Mark all read error: $e');

      return jsonResponse(500, {'message': 'Failed to update notifications.'});
    }
  }

  /// DELETE `/api/notifications/<id>`
  Future<Response> delete(Request request, String id) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      if (!_objectIdPattern.hasMatch(id)) {
        return jsonResponse(400, {'message': 'Invalid notification ID.'});
      }

      final result = await _notifications.deleteOne(
        where.eq('_id', ObjectId.fromHexString(id)).eq('userId', user.id),
      );

      if (result.nRemoved == 0) {
        return jsonResponse(404, {'message': 'Notification not found.'});
      }

      return jsonResponse(200, {'message': 'Notification deleted.'});
    } catch (e) {
      print('Delete notification error: $e');

      return jsonResponse(500, {'message': 'Failed to delete notification.'});
    }
  }
}
