import 'package:shelf_router/shelf_router.dart';

import '../controllers/review_controller.dart';

void registerReviewRoutes(Router router, ReviewController controller) {
  // POST: The patient reviews a completed appointment (once).
  router.post('/api/appointments/<id>/review', controller.createReview);

  // GET: The logged-in patient's own reviews.
  router.get('/api/reviews/mine', controller.myReviews);

  // PATCH: The patient changes their rating or comment.
  router.patch('/api/reviews/<id>', controller.updateReview);

  // GET: A doctor's reviews, newest first. No login needed.
  router.get('/api/doctors/<id>/reviews', controller.doctorReviews);

  // DELETE: An admin removes an abusive or fake review.
  router.delete('/api/admin/reviews/<id>', controller.deleteReview);
}
