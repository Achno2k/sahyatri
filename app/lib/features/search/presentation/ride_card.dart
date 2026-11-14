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
    final name = driver['name'] as String? ?? '';
    final instant = ride['booking_mode'] == 'instant';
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
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(rideTime(at(ride['depart_at'])), style: t.titleMedium),
                      const SizedBox(height: 22),
                      Text(rideTime(at(ride['arrive_at'])), style: t.titleMedium),
                    ],
                  ),
                  const SizedBox(width: 12),
                  const Padding(padding: EdgeInsets.only(top: 6), child: RouteMarkers(gap: 30)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text((ride['origin'] as Json)['name'] as String, style: t.bodyLarge),
                        const SizedBox(height: 20),
                        Text((ride['destination'] as Json)['name'] as String, style: t.bodyLarge),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(rupees(ride['price_paise'] as int), style: t.headlineSmall),
                      Text('per seat', style: t.bodySmall),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(rideDate(at(ride['depart_at'])), style: t.bodySmall),
              const Divider(height: 28),
              Row(
                children: [
                  CircleAvatar(
                    radius: 15,
                    backgroundColor: AppColors.ink,
                    child: Text(
                      name.isEmpty ? '?' : name.characters.first.toUpperCase(),
                      style: t.labelSmall?.copyWith(color: AppColors.paper),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text('$name · ${driverRating(driver)}', style: t.titleSmall)),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _Chip(
                    icon: instant ? Icons.bolt : Icons.how_to_reg_outlined,
                    label: modeLabel(ride),
                    color: instant ? AppColors.brandDark : AppColors.ink,
                    background: instant ? AppColors.accentSoft.withValues(alpha: 0.22) : AppColors.lineSoft,
                  ),
                  _Chip(
                    icon: Icons.event_seat_outlined,
                    label: '$left ${left == 1 ? 'seat' : 'seats'} left',
                    color: AppColors.ink,
                    background: AppColors.lineSoft,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.icon, required this.label, required this.color, required this.background});

  final IconData icon;
  final String label;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color)),
        ],
      ),
    );
  }
}

/// Origin ring, connecting line and destination square, as on the Find and Results prototypes.
class RouteMarkers extends StatelessWidget {
  const RouteMarkers({super.key, this.gap = 52});

  /// Length of the line between the two markers.
  final double gap;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: AppColors.ink, width: 2)),
        ),
        Container(width: 2, height: gap, color: AppColors.line),
        Container(width: 11, height: 11, decoration: BoxDecoration(color: AppColors.brand, borderRadius: BorderRadius.circular(2))),
      ],
    );
  }
}
