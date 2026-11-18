import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../rides/data/rides_repo.dart';
import '../data/publish_repo.dart';
import 'publish_widgets.dart';

/// "Your ride is live": what was published, then View ride / Publish another.
class RideLivePage extends StatelessWidget {
  const RideLivePage({super.key, required this.ride, required this.draft, required this.onAnother});
  final RideSummary ride;
  final RideDraft draft;
  final VoidCallback onAnother;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final muted = t.bodyMedium?.copyWith(color: AppColors.muted);
    final note = ride.note;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 28, 16, 24),
      children: [
        Center(
          child: Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(color: AppColors.successSoft, shape: BoxShape.circle),
            child: const Icon(Icons.check, color: AppColors.success, size: 34),
          ),
        ),
        const SizedBox(height: 14),
        Text('Your ride is live', style: t.headlineMedium, textAlign: TextAlign.center),
        const SizedBox(height: 6),
        Text('Passengers going your way can find it in search now.', style: muted, textAlign: TextAlign.center),
        const SizedBox(height: 24),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(rideDateTime(ride.departAt), style: t.titleMedium),
                const Divider(height: 24),
                _Stop(area: ride.from, spot: draft.pickup.name, first: true),
                _Stop(area: ride.to, spot: draft.drop.name, first: false),
                const SizedBox(height: 8),
                Text('${routeSubtitle(draft.route)} · ${durationText(draft.route.durationS)}', style: t.bodySmall),
                const Divider(height: 24),
                Text(
                  '${ride.seatsTotal} ${ride.seatsTotal == 1 ? 'seat' : 'seats'} at ${rupees(ride.pricePaise)} each, paid to you directly. '
                  '${ride.bookingMode == 'instant' ? 'Instant booking' : 'You review every request'}.',
                  style: muted,
                ),
                // fee_paise is 0 when the booking fee is off (GET /config), the launch setting.
                if (ride.feePaise > 0) ...[
                  const SizedBox(height: 6),
                  Text('Passengers also pay a ${rupees(ride.feePaise)} booking fee per seat in the app.', style: muted),
                ],
                if (note != null && note.isNotEmpty) ...[
                  const Divider(height: 24),
                  Text('YOUR NOTE FOR PASSENGERS', style: t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted)),
                  const SizedBox(height: 4),
                  Text(note, style: t.bodyMedium),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text('The exact pickup spot is shown only to passengers with a confirmed seat.', style: t.bodySmall, textAlign: TextAlign.center),
        const SizedBox(height: 24),
        FilledButton(onPressed: () => context.go(Routes.myRide(ride.id)), child: const Text('View ride')),
        const SizedBox(height: 10),
        OutlinedButton(onPressed: onAnother, child: const Text('Publish another')),
      ],
    );
  }
}

/// Area name over the exact spot, with an origin ring or destination square.
class _Stop extends StatelessWidget {
  const _Stop({required this.area, required this.spot, required this.first});
  final String area;
  final String spot;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 11,
            height: 11,
            decoration: first
                ? BoxDecoration(shape: BoxShape.circle, border: Border.all(color: AppColors.ink, width: 2))
                : BoxDecoration(color: AppColors.brand, borderRadius: BorderRadius.circular(2)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(area, style: t.titleSmall), Text(spot, style: t.bodySmall)],
            ),
          ),
        ],
      ),
    );
  }
}
