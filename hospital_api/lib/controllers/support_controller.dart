import 'dart:convert';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import 'package:hospital_api/middleware/auth_middleware.dart';
import 'package:hospital_api/services/auth_service.dart';
import 'package:hospital_api/services/notification_service.dart';

/// Support tickets: a user asks a question, the user and admins reply.
///
/// - `support` holds one document per ticket (subject, status, owner).
/// - `messages` holds the replies of every ticket, linked by `ticketId`.
///
/// Status: `open` (waiting for the clinic), `answered` (the clinic replied),
/// `closed` (finished, no more replies).
class SupportController {
  static final RegExp _objectIdPattern = RegExp(r'^[0-9a-fA-F]{24}$');

  static const int _maxSubject = 150;
  static const int _maxText = 2000;
  static const Set<String> _statuses = {'open', 'answered', 'closed'};

  final Db db;

  SupportController(this.db);

  late final NotificationService _notify = NotificationService(db);

  DbCollection get _tickets => db.collection('support');
  DbCollection get _messages => db.collection('messages');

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

  String _idText(Object? id) => id is ObjectId ? id.oid : id.toString();

  String _now() => DateTime.now().toUtc().toIso8601String();

  Map<String, dynamic> _ticketJson(Map<String, dynamic> ticket) {
    return {
      'id': _idText(ticket['_id']),
      'userId': ticket['userId'],
      'userName': ticket['userName'],
      'userRole': ticket['userRole'],
      'subject': ticket['subject'],
      'appointmentId': ticket['appointmentId'],
      'status': ticket['status'],
      'messageCount': ticket['messageCount'] ?? 0,
      'lastMessageAt': ticket['lastMessageAt'],
      'createdAt': ticket['createdAt'],
      'closedAt': ticket['closedAt'],
    };
  }

  Map<String, dynamic> _messageJson(Map<String, dynamic> message) {
    return {
      'id': _idText(message['_id']),
      'senderId': message['senderId'],
      'senderName': message['senderName'],
      'senderRole': message['senderRole'],
      // true when the clinic (an admin) wrote it.
      'fromClinic': message['senderRole'] == 'admin',
      'text': message['text'],
      'createdAt': message['createdAt'],
    };
  }

  Future<Map<String, dynamic>?> _user(String id) {
    return db.collection('users').findOne(
      where.eq('_id', ObjectId.fromHexString(id)),
    );
  }

  /// The ticket, or null if it is missing or [user] may not see it.
  Future<Map<String, dynamic>?> _visibleTicket(AuthUser user, String id) async {
    if (!_objectIdPattern.hasMatch(id)) {
      return null;
    }

    final ticket = await _tickets.findOne(
      where.eq('_id', ObjectId.fromHexString(id)),
    );

    if (ticket == null) {
      return null;
    }

    return user.isAdmin || ticket['userId'] == user.id ? ticket : null;
  }

  Future<void> _notifyAdmins(String title, String message) async {
    try {
      final admins = await db
          .collection('users')
          .find(where.eq('role', 'admin').ne('disabled', true))
          .toList();

      for (final admin in admins) {
        await _notify.send(
          userId: admin['_id'],
          type: 'support_message',
          title: title,
          message: message,
        );
      }
    } catch (e) {
      print('Notify admins error: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Endpoints
  // ---------------------------------------------------------------------------

  /// POST /api/support
  /// { "subject", "message", "appointmentId"? }  Any logged-in user.
  Future<Response> create(Request request) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      final data = await _readBody(request);

      if (data == null) {
        return jsonResponse(400, {'message': 'Send a JSON object as the body.'});
      }

      final subject = data['subject']?.toString().trim() ?? '';
      final text = data['message']?.toString().trim() ?? '';

      if (subject.isEmpty || text.isEmpty) {
        return jsonResponse(400, {'message': 'subject and message are required.'});
      }

      if (subject.length > _maxSubject || text.length > _maxText) {
        return jsonResponse(400, {
          'message': 'subject can be at most $_maxSubject characters and '
              'message at most $_maxText.',
        });
      }

      // An optional appointment the question is about. It must be the
      // user's own, so nobody can attach someone else's appointment.
      String? appointmentId;
      final rawAppointment = data['appointmentId']?.toString().trim() ?? '';

      if (rawAppointment.isNotEmpty) {
        if (!_objectIdPattern.hasMatch(rawAppointment)) {
          return jsonResponse(400, {'message': 'Invalid appointment ID.'});
        }

        final appointment = await db.collection('appointments').findOne(
          where.eq('_id', ObjectId.fromHexString(rawAppointment)),
        );

        final owns = appointment != null &&
            (appointment['patientId'] == user.id ||
                (user.isDoctor && appointment['doctorId'] == user.doctorId));

        if (!owns) {
          return jsonResponse(404, {'message': 'Appointment not found.'});
        }

        appointmentId = rawAppointment;
      }

      final account = await _user(user.id);
      final name = account?['fullName']?.toString() ?? 'User';
      final now = _now();
      final ticketId = ObjectId();

      final ticket = <String, dynamic>{
        '_id': ticketId,
        'userId': user.id,
        'userName': name,
        'userRole': user.role,
        'subject': subject,
        'appointmentId': appointmentId,
        'status': 'open',
        'messageCount': 1,
        'lastMessageAt': now,
        'createdAt': now,
      };

      await _tickets.insertOne(ticket);

      await _messages.insertOne({
        'ticketId': ticketId.oid,
        'senderId': user.id,
        'senderName': name,
        'senderRole': user.role,
        'text': text,
        'createdAt': now,
      });

      await _notifyAdmins('New support request', '$name asked: $subject');

      return jsonResponse(201, {
        'message': 'Your request was sent. The clinic will reply here.',
        'ticket': _ticketJson(ticket),
      });
    } catch (e) {
      print('Create support ticket error: $e');

      return jsonResponse(500, {'message': 'Failed to send your request.'});
    }
  }

  /// GET /api/support/mine  The logged-in user's tickets, newest activity first.
  Future<Response> mine(Request request) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      final tickets = await _tickets
          .find(where
              .eq('userId', user.id)
              .sortBy('lastMessageAt', descending: true))
          .toList();

      return jsonResponse(200, {
        'count': tickets.length,
        'tickets': tickets.map(_ticketJson).toList(),
      });
    } catch (e) {
      print('My tickets error: $e');

      return jsonResponse(500, {'message': 'Failed to load your requests.'});
    }
  }

  /// GET `/api/support/<id>`  One ticket with all its messages, oldest first.
  /// The user who opened it, or an admin.
  Future<Response> getOne(Request request, String id) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      final ticket = await _visibleTicket(user, id);

      if (ticket == null) {
        return jsonResponse(404, {'message': 'Request not found.'});
      }

      final messages = await _messages
          .find(where.eq('ticketId', id).sortBy('createdAt'))
          .toList();

      return jsonResponse(200, {
        'ticket': _ticketJson(ticket),
        'messages': messages.map(_messageJson).toList(),
      });
    } catch (e) {
      print('Get ticket error: $e');

      return jsonResponse(500, {'message': 'Failed to load the request.'});
    }
  }

  /// POST `/api/support/<id>/messages`  { "text" }
  /// The user who opened it, or an admin.
  Future<Response> reply(Request request, String id) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      final ticket = await _visibleTicket(user, id);

      if (ticket == null) {
        return jsonResponse(404, {'message': 'Request not found.'});
      }

      if (ticket['status'] == 'closed') {
        return jsonResponse(409, {
          'message': 'This request is closed. Please open a new one.',
        });
      }

      final data = await _readBody(request);
      final text = data?['text']?.toString().trim() ?? '';

      if (text.isEmpty) {
        return jsonResponse(400, {'message': 'text is required.'});
      }

      if (text.length > _maxText) {
        return jsonResponse(400, {
          'message': 'text can be at most $_maxText characters.',
        });
      }

      final account = await _user(user.id);
      final name = user.isAdmin
          ? 'Clinic support'
          : account?['fullName']?.toString() ?? 'User';
      final now = _now();
      final fromClinic = user.isAdmin && ticket['userId'] != user.id;

      final message = <String, dynamic>{
        '_id': ObjectId(),
        'ticketId': id,
        'senderId': user.id,
        'senderName': name,
        'senderRole': fromClinic ? 'admin' : ticket['userRole'],
        'text': text,
        'createdAt': now,
      };

      await _messages.insertOne(message);

      // A clinic reply means "answered"; a reply from the user means the
      // clinic has something to read again.
      await _tickets.updateOne(
        where.eq('_id', ticket['_id']),
        modify
            .set('status', fromClinic ? 'answered' : 'open')
            .set('lastMessageAt', now)
            .inc('messageCount', 1),
      );

      if (fromClinic) {
        await _notify.send(
          userId: ticket['userId'],
          type: 'support_reply',
          title: 'The clinic replied',
          message: 'New reply to "${ticket['subject']}".',
        );
      } else {
        await _notifyAdmins(
          'Support reply',
          '${ticket['userName']} replied to "${ticket['subject']}".',
        );
      }

      return jsonResponse(201, {
        'message': 'Reply sent.',
        'reply': _messageJson(message),
        'status': fromClinic ? 'answered' : 'open',
      });
    } catch (e) {
      print('Support reply error: $e');

      return jsonResponse(500, {'message': 'Failed to send the reply.'});
    }
  }

  /// PATCH `/api/support/<id>/close`  The user who opened it, or an admin.
  Future<Response> close(Request request, String id) async {
    final user = authUserOf(request);

    if (user == null) {
      return jsonResponse(401, {'message': 'Please log in.'});
    }

    try {
      final ticket = await _visibleTicket(user, id);

      if (ticket == null) {
        return jsonResponse(404, {'message': 'Request not found.'});
      }

      if (ticket['status'] == 'closed') {
        return jsonResponse(409, {'message': 'This request is already closed.'});
      }

      await _tickets.updateOne(
        where.eq('_id', ticket['_id']),
        modify
            .set('status', 'closed')
            .set('closedAt', _now())
            .set('closedBy', user.id),
      );

      if (user.id != ticket['userId']) {
        await _notify.send(
          userId: ticket['userId'],
          type: 'support_closed',
          title: 'Request closed',
          message: 'The clinic closed your request "${ticket['subject']}".',
        );
      }

      return jsonResponse(200, {'message': 'Request closed.'});
    } catch (e) {
      print('Close ticket error: $e');

      return jsonResponse(500, {'message': 'Failed to close the request.'});
    }
  }

  /// GET /api/admin/support?status=open|answered|closed|all  (default open)
  /// Admins only. Newest activity first.
  Future<Response> adminList(Request request) async {
    final denied = denyUnlessAdmin(request);

    if (denied != null) {
      return denied;
    }

    try {
      final status = request.url.queryParameters['status'] ?? 'open';

      if (status != 'all' && !_statuses.contains(status)) {
        return jsonResponse(400, {
          'message': 'status must be open, answered, closed or all.',
        });
      }

      var selector = where.sortBy('lastMessageAt', descending: true);

      if (status != 'all') {
        selector = where
            .eq('status', status)
            .sortBy('lastMessageAt', descending: true);
      }

      final tickets = await _tickets.find(selector).toList();

      return jsonResponse(200, {
        'count': tickets.length,
        'tickets': tickets.map(_ticketJson).toList(),
      });
    } catch (e) {
      print('Admin support list error: $e');

      return jsonResponse(500, {'message': 'Failed to load requests.'});
    }
  }
}
