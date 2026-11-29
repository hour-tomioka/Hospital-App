import 'package:shelf_router/shelf_router.dart';

import '../controllers/support_controller.dart';

/// Every route needs a login. Users see only their own requests; admins see
/// all of them.
void registerSupportRoutes(Router router, SupportController controller) {
  // POST: Ask the clinic a question (opens a request).
  router.post('/api/support', controller.create);

  // GET: My requests. Registered before `<id>` so "mine" is not read as an ID.
  router.get('/api/support/mine', controller.mine);

  // GET: One request with all its messages.
  router.get('/api/support/<id>', controller.getOne);

  // POST: Reply in a request (the user or an admin).
  router.post('/api/support/<id>/messages', controller.reply);

  // PATCH: Close a request.
  router.patch('/api/support/<id>/close', controller.close);

  // GET: Admin inbox (?status=open|answered|closed|all).
  router.get('/api/admin/support', controller.adminList);
}
