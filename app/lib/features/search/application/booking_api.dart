import 'package:dio/dio.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';

typedef Json = Map<String, dynamic>;

/// POST /rides/{id}/bookings. ApiClient.post takes no headers, so this goes through its dio
/// (same auth + refresh interceptors). Reuse [idempotencyKey] when retrying the same request.
Future<Json> requestSeats(ApiClient api, String rideId, int seats, String idempotencyKey) async {
  try {
    final r = await api.dio.post(
      '/rides/$rideId/bookings',
      data: {'seats': seats},
      options: Options(headers: {'Idempotency-Key': idempotencyKey}),
    );
    return r.data as Json;
  } on DioException catch (e) {
    throw mapDioException(e);
  }
}

/// Dev-mode checkout (PAYMENTS_DEV_MODE): the server accepts these values in place of Razorpay's.
Future<Json> payTest(ApiClient api, Json booking) async => (await api.post(
      '/bookings/${booking['id']}/payment/verify',
      data: {
        'razorpay_order_id': (booking['payment'] as Json)['gateway_order_id'],
        'razorpay_payment_id': 'dev_pay', // exact value; the server records its own id
        'razorpay_signature': 'dev',
      },
    )) as Json;

/// User-facing text for a booking or payment failure.
String bookingErrorText(ApiException e) {
  if (e is! ApiError) return e.message;
  return switch (e.code) {
    'own_ride' => "This is your own ride, so you can't book it.",
    'onboarding_required' => 'Finish your profile before booking a seat.',
    'seats_unavailable' => 'Not enough seats left on this ride. Try fewer seats.',
    'already_booked' => 'You already have a booking on this ride.',
    'too_many_holds' => 'You already have 2 unpaid bookings. Pay for one or let it expire first.',
    'booking_closed' => 'Booking has closed for this ride.',
    'deadline_passed' => 'Your seat hold expired. Request the seats again.',
    'payment_invalid' => "The payment didn't go through. Please try again.",
    'idempotency_conflict' => 'Something changed while sending. Please try again.',
    'not_found' => 'This ride is no longer available.',
    'validation_error' => e.fields.values.firstOrNull ?? e.message,
    _ => e.message,
  };
}

/// Approval rides stop taking requests this long before departure (backend bookings.approvalCutoff).
const approvalCutoff = Duration(hours: 5);

/// Whether a ride with this mode and departure can still take a booking right now.
bool bookingOpen(String mode, DateTime departAt) =>
    departAt.difference(DateTime.now()) > (mode == 'instant' ? Duration.zero : approvalCutoff);
