import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/location/owner_tracker.dart';
import '../data/trip_repo.dart';

/// The owner tracker's uploader: POST /rides/{id}/location. A 409 `tracking_off` (ride ended,
/// cancelled or not ours) becomes [TrackingEnded], which stops the tracker. Other errors are
/// rethrown so the tracker keeps the fixes for its next flush.
FixUploader ownerFixUploader(TripRepo repo) => (rideId, batch) async {
  try {
    await repo.uploadFixes(rideId, batch);
  } on ApiError catch (e) {
    if (e.status == 409 && e.code == 'tracking_off') throw TrackingEnded();
    rethrow;
  }
};

/// Clear copy for the trip write refusals (openapi Conflict codes).
String tripErrorText(ApiException e, {DateTime? departAt}) {
  if (e is ApiError) {
    switch (e.code) {
      case 'too_early':
        final from = departAt == null ? '30 minutes before departure' : '${rideTime(departAt.subtract(const Duration(minutes: 30)))}, 30 minutes before departure';
        return 'Too early. You can head out from $from.';
      case 'no_confirmed_bookings':
        return 'You need at least one confirmed passenger to start the trip.';
      case 'invalid_state':
        return 'The trip has to be started before it can be ended.';
    }
  }
  return e.message;
}
