import 'package:shelf_router/shelf_router.dart';

import '../controllers/notification_controller.dart';

/// Every route needs a login. Users only ever see their own notifications.
void registerNotificationRoutes(
  Router router,
  NotificationController controller,
) {
  // GET: My notifications, newest first (?unread=true&limit=20&skip=0).
  router.get('/api/notifications', controller.list);

  // GET: Just the number of unread notifications, for a badge.
  router.get('/api/notifications/unread-count', controller.unreadCount);

  // PATCH: Mark everything as read.
  router.patch('/api/notifications/read-all', controller.markAllRead);

  // PATCH: Mark one as read.  DELETE: remove one.
  router.patch('/api/notifications/<id>/read', controller.markRead);
  router.delete('/api/notifications/<id>', controller.delete);
}
