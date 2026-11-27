import 'package:shelf_router/shelf_router.dart';

import '../controllers/auth_controller.dart';

void registerAuthRoutes(Router router, AuthController controller) {
  // POST: Log in with email and password, returns a token.
  router.post('/api/auth/login', controller.login);

  // GET: The logged-in patient's own profile.
  router.get('/api/auth/me', controller.me);

  // POST: Log out everywhere (all tokens of this account stop working).
  router.post('/api/auth/logout', controller.logout);

  // POST: Change the password, returns a fresh token.
  router.post('/api/auth/change-password', controller.changePassword);
}
