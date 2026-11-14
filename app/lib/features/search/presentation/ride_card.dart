import 'package:flutter/material.dart';

import '../../../core/format.dart';
import '../../../core/theme.dart';
import '../application/booking_api.dart';

DateTime at(Object? iso) => DateTime.parse(iso as String);

String driverRating(Json driver) {
  final avg = driver['rating_avg'] as num?;
  return avg == null ? 'New' : '${avg.toStringAsFixed(1)} ★ (${driver['rating_count']})';
}

String modeLabel(Json ride) => ride['booking_mode'] == 'instant' ? 'Instant booking' : 'Driver approves requests';

/// One RideSummary: times, places, driver, price per seat, seats left.
class RideCard extends StatelessWidget {
  const RideCard({super.key, required this.ride, this.onTap});

  final Json ride;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final driver = ride['driver'] as Json;
    final left = ride['seats_left'] as int;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${rideTime(at(ride['depart_at']))}  ${(ride['origin'] as Json)['name']}', style: t.titleMedium),
                        const SizedBox(height: 4),
                        Text(
                          '${rideTime(at(ride['arrive_at']))}  ${(ride['destination'] as Json)['name']}',
                          style: t.titleMedium,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(rupees(ride['price_paise'] as int), style: t.headlineSmall),
                ],
              ),
              const SizedBox(height: 4),
              Text(rideDate(at(ride['depart_at'])), style: t.bodySmall),
              const Divider(height: 24),
              Row(
                children: [
                  const Icon(Icons.person_outline, size: 18, color: AppColors.muted),
                  const SizedBox(width: 6),
                  Expanded(child: Text('${driver['name']} · ${driverRating(driver)}', style: t.bodyMedium)),
                  Text('$left ${left == 1 ? 'seat' : 'seats'} left', style: t.bodySmall),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(
                    ride['booking_mode'] == 'instant' ? Icons.bolt : Icons.how_to_reg_outlined,
                    size: 18,
                    color: AppColors.brand,
                  ),
                  const SizedBox(width: 6),
                  Text(modeLabel(ride), style: t.bodySmall?.copyWith(color: AppColors.brand)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
