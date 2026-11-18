import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../application/booking_api.dart';
import '../../trip/data/trip_repo.dart' show feeEnabledProvider;
import '../../../core/widgets/ink_header.dart';
import 'ride_card.dart';

final _bookingProvider = FutureProvider.autoDispose.family<Json, String>(
  (ref, id) async => (await ref.read(apiClientProvider).get('/bookings/$id')) as Json,
);

/// Pays the booking fee for an awaiting_payment booking, then shows the outcome.
/// With the fee switch off there is no checkout: it only points to the booking.
class PayScreen extends ConsumerWidget {
  const PayScreen({super.key, required this.bookingId});
  final String bookingId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget plain(Widget child) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [const InkHeader(title: 'Booking'), Expanded(child: child)],
        );
    final feeOn = ref.watch(feeEnabledProvider);
    if (!feeOn.hasValue) return Scaffold(body: plain(const Center(child: CircularProgressIndicator())));
    if (feeOn.value != true) {
      return Scaffold(
        body: plain(
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('No payment is needed in the app.'),
                TextButton(onPressed: () => context.go(Routes.booking(bookingId)), child: const Text('View booking')),
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: ref.watch(_bookingProvider(bookingId)).when(
            data: (b) => _Pay(booking: b, reload: () => ref.invalidate(_bookingProvider(bookingId))),
            loading: () => plain(const Center(child: CircularProgressIndicator())),
            error: (e, _) => plain(
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(e is ApiException ? bookingErrorText(e) : 'Something went wrong'),
                    TextButton(onPressed: () => ref.invalidate(_bookingProvider(bookingId)), child: const Text('Try again')),
                  ],
                ),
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
    final t = Theme.of(context).textTheme;
    final status = _b['status'] as String;
    final (String title, List<Widget> body, List<Widget> actions) = switch (status) {
      'awaiting_payment' => ('Pay the booking fee', _awaiting(t), _payActions(t)),
      'confirmed' => ('Booking', _done(t, 'Seat booked', 'Your booking is confirmed. Have a good trip!'), _doneActions()),
      'pending_approval' => (
          'Booking',
          _done(
            t,
            'Request sent',
            'The driver has until ${_deadline()} to accept. If they decline or don\'t answer, '
                'your booking fee is refunded.',
          ),
          _doneActions(),
        ),
      'expired' => ('Booking', _closed(t, 'Your seat hold expired. Any payment made is refunded. Request the seats again.'), _backActions()),
      _ => ('Booking', _closed(t, 'This booking is ${status.replaceAll('_', ' ')}.'), _backActions()),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkHeader(title: title),
        Expanded(
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: body),
        ),
        Container(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + MediaQuery.paddingOf(context).bottom),
          decoration: const BoxDecoration(
            color: AppColors.card,
            border: Border(top: BorderSide(color: AppColors.line)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: actions),
        ),
      ],
    );
  }

  String _deadline() {
    final d = _b['approval_expires_at'] as String?;
    return d == null ? 'the deadline' : rideDateTime(at(d));
  }

  /// Route, date, driver and the money lines.
  Widget _summary(TextTheme t, {required bool payNow}) {
    final ride = _b['ride'] as Json;
    final seats = _b['seats'] as int;
    final driver = (ride['driver'] as Json?)?['name'] as String?;
    final depart = at(ride['depart_at']);
    final fee = rupees(_b['fee_total_paise'] as int);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${(ride['origin'] as Json)['name']} → ${(ride['destination'] as Json)['name']}', style: t.titleMedium),
            const SizedBox(height: 2),
            Text(
              '${rideDate(depart)} · ${rideTime(depart)}${driver == null ? '' : ' · with $driver'}',
              style: t.bodySmall,
            ),
            const Divider(height: 24),
            _Row('Seats', '$seats'),
            _Row('Seat price, paid to the driver after the ride', rupees((_b['seat_price_paise'] as int) * seats)),
            _Row(payNow ? 'Booking fee (pay now)' : 'Booking fee paid', fee),
            if (payNow) ...[
              const Divider(height: 20),
              Row(
                children: [
                  Expanded(child: Text('You pay now', style: t.titleMedium)),
                  Text(fee, style: t.headlineSmall),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _awaiting(TextTheme t) => [
        _summary(t, payNow: true),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.accentSoft.withValues(alpha: 0.22), borderRadius: BorderRadius.circular(14)),
          child: Row(
            children: [
              const Icon(Icons.timer_outlined, size: 18, color: AppColors.brandDark),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Pay before ${rideTime(at(_b['hold_expires_at']))} or the seats are released.',
                  style: t.bodyMedium?.copyWith(color: AppColors.brandDark),
                ),
              ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!, style: t.bodyMedium?.copyWith(color: AppColors.danger)),
          ),
      ];

  List<Widget> _payActions(TextTheme t) {
    final payment = _b['payment'] as Json?;
    final ready = payment != null && payment['gateway_order_id'] != null;
    if (!ready) {
      return [
        Text('Setting up the payment…', style: t.bodyMedium, textAlign: TextAlign.center),
        TextButton(onPressed: widget.reload, child: const Text('Refresh')),
      ];
    }
    if (payment['dev_mode'] == true) {
      return [FilledButton(onPressed: _busy ? null : _pay, child: Text('Pay (test) ${rupees(_b['fee_total_paise'] as int)}'))];
    }
    // shortcut: no Razorpay checkout yet, only dev-mode payments; add razorpay_flutter when keys exist.
    return [Text('Online payment is not available in this build yet.', style: t.bodyMedium, textAlign: TextAlign.center)];
  }

  List<Widget> _done(TextTheme t, String title, String body) => [
        const SizedBox(height: 8),
        Center(
          child: Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(color: AppColors.successSoft, shape: BoxShape.circle),
            child: const Icon(Icons.check, color: AppColors.success, size: 34),
          ),
        ),
        const SizedBox(height: 14),
        Text(title, style: t.headlineMedium, textAlign: TextAlign.center),
        const SizedBox(height: 6),
        Text(body, style: t.bodyMedium?.copyWith(color: AppColors.muted), textAlign: TextAlign.center),
        const SizedBox(height: 24),
        _summary(t, payNow: false),
      ];

  List<Widget> _doneActions() {
    final rideId = (_b['ride'] as Json)['id'] as String;
    return [
      FilledButton(onPressed: () => context.push(Routes.booking(_b['id'] as String)), child: const Text('View booking')),
      const SizedBox(height: 10),
      OutlinedButton(onPressed: () => context.push(Routes.chatForRide(rideId)), child: const Text('Message driver')),
    ];
  }

  List<Widget> _closed(TextTheme t, String message) => [
        _summary(t, payNow: false),
        const SizedBox(height: 16),
        Text(message, style: t.bodyLarge),
      ];

  List<Widget> _backActions() => [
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
          Expanded(child: Text(label, style: t.bodyMedium?.copyWith(color: AppColors.muted))),
          const SizedBox(width: 12),
          Text(value, style: t.titleSmall),
        ],
      ),
    );
  }
}
