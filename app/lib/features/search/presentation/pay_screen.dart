import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../application/booking_api.dart';
import 'ride_card.dart';

final _bookingProvider = FutureProvider.autoDispose.family<Json, String>(
  (ref, id) async => (await ref.read(apiClientProvider).get('/bookings/$id')) as Json,
);

/// Pays the booking fee for an awaiting_payment booking, then shows the outcome.
class PayScreen extends ConsumerWidget {
  const PayScreen({super.key, required this.bookingId});
  final String bookingId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(title: const Text('Booking')),
      body: ref.watch(_bookingProvider(bookingId)).when(
            data: (b) => _Pay(booking: b, reload: () => ref.invalidate(_bookingProvider(bookingId))),
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(e is ApiException ? bookingErrorText(e) : 'Something went wrong'),
                  TextButton(onPressed: () => ref.invalidate(_bookingProvider(bookingId)), child: const Text('Try again')),
                ],
              ),
            ),
          ),
    );
  }
}

class _Pay extends ConsumerStatefulWidget {
  const _Pay({required this.booking, required this.reload});
  final Json booking;
  final VoidCallback reload;

  @override
  ConsumerState<_Pay> createState() => _PayState();
}

class _PayState extends ConsumerState<_Pay> {
  late Json _b = widget.booking;
  bool _busy = false;
  String? _error;

  @override
  void didUpdateWidget(_Pay old) {
    super.didUpdateWidget(old);
    if (old.booking != widget.booking) _b = widget.booking;
  }

  Future<void> _pay() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final b = await payTest(ref.read(apiClientProvider), _b);
      if (mounted) setState(() => _b = b);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = bookingErrorText(e));
      if (e is ApiError && e.code == 'deadline_passed') widget.reload(); // shows the expired booking
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ride = _b['ride'] as Json;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        RideCard(ride: ride),
        const SizedBox(height: 20),
        ...switch (_b['status']) {
          'awaiting_payment' => _awaiting(context),
          'confirmed' => _done(context, 'Seat booked', 'Your booking is confirmed. Have a good trip!'),
          'pending_approval' => _done(
              context,
              'Request sent',
              'The driver has until ${_deadline()} to accept. If they decline or don\'t answer, '
                  'your booking fee is refunded.',
            ),
          'expired' => _closed(context, 'Your seat hold expired. Any payment made is refunded. Request the seats again.'),
          _ => _closed(context, 'This booking is ${(_b['status'] as String).replaceAll('_', ' ')}.'),
        },
      ],
    );
  }

  String _deadline() {
    final d = _b['approval_expires_at'] as String?;
    return d == null ? 'the deadline' : rideDateTime(at(d));
  }

  List<Widget> _awaiting(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final payment = _b['payment'] as Json?;
    final seats = _b['seats'] as int;
    final ready = payment != null && payment['gateway_order_id'] != null;
    return [
      Text('Pay the booking fee', style: t.headlineSmall),
      const SizedBox(height: 12),
      _Row('Seats', '$seats'),
      _Row('Booking fee (pay now)', rupees(_b['fee_total_paise'] as int)),
      _Row('Seat price (to the driver after the ride)', rupees((_b['seat_price_paise'] as int) * seats)),
      const SizedBox(height: 8),
      Text('Pay before ${rideTime(at(_b['hold_expires_at']))} or the seats are released.', style: t.bodySmall),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!, style: const TextStyle(color: AppColors.danger)),
        ),
      const SizedBox(height: 20),
      if (!ready) ...[
        Text('Setting up the payment…', style: t.bodyMedium),
        TextButton(onPressed: widget.reload, child: const Text('Refresh')),
      ] else if (payment['dev_mode'] == true)
        FilledButton(onPressed: _busy ? null : _pay, child: Text('Pay (test) ${rupees(_b['fee_total_paise'] as int)}'))
      else
        // shortcut: no Razorpay checkout yet, only dev-mode payments; add razorpay_flutter when keys exist.
        Text('Online payment is not available in this build yet.', style: t.bodyMedium),
    ];
  }

  List<Widget> _done(BuildContext context, String title, String body) {
    final t = Theme.of(context).textTheme;
    final rideId = (_b['ride'] as Json)['id'] as String;
    return [
      const Icon(Icons.check_circle, color: AppColors.success, size: 48),
      const SizedBox(height: 12),
      Text(title, style: t.headlineMedium, textAlign: TextAlign.center),
      const SizedBox(height: 8),
      Text(body, style: t.bodyMedium, textAlign: TextAlign.center),
      const SizedBox(height: 24),
      FilledButton(onPressed: () => context.push(Routes.booking(_b['id'] as String)), child: const Text('View booking')),
      const SizedBox(height: 12),
      OutlinedButton(onPressed: () => context.push(Routes.chatForRide(rideId)), child: const Text('Message driver')),
    ];
  }

  List<Widget> _closed(BuildContext context, String message) => [
        Text(message, style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 16),
        OutlinedButton(
          onPressed: () => context.canPop() ? context.pop() : context.go(Routes.search),
          child: const Text('Back'),
        ),
      ];
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label, style: t.bodyMedium)),
          Text(value, style: t.titleSmall),
        ],
      ),
    );
  }
}
