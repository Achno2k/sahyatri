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
  const RideCard({super.key, required this.ride, this.onTap, this.showDate = true, this.mine = false});

  final Json ride;

  /// Off in lists whose header already names the date.
  final bool showDate;
  final VoidCallback? onTap;

  /// The caller drives this ride: tagged so drivers searching their own route are not confused (QA-14).
  final bool mine;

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
                  Expanded(child: RouteTimeline(ride: ride)),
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
              if (showDate) ...[
                const SizedBox(height: 8),
                Text(rideDate(at(ride['depart_at'])), style: t.bodySmall),
              ],
              const Divider(height: 28),
              Row(
                children: [
                  DriverAvatar(name: name, radius: 15),
                  const SizedBox(width: 10),
                  Expanded(child: Text('$name · ${driverRating(driver)}', style: t.titleSmall)),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (mine) const _Chip(icon: Icons.person_outline, label: 'Your ride', color: AppColors.paper, background: AppColors.ink),
                  _Chip(
                    icon: instant ? Icons.bolt : Icons.how_to_reg_outlined,
                    label: modeLabel(ride),
                    color: instant ? AppColors.brandDark : AppColors.ink,
                    background: instant ? AppColors.accentSoft.withValues(alpha: 0.22) : AppColors.lineSoft,
                  ),
                  _Chip(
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

/// Driver initials on a soft circle, as on the Detail prototype. Shared by the list card and ride detail.
class DriverAvatar extends StatelessWidget {
  const DriverAvatar({super.key, required this.name, this.radius = 24});

  final String name;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return CircleAvatar(
      radius: radius,
      backgroundColor: AppColors.lineSoft,
      child: Text(initials(name), style: radius < 20 ? t.labelSmall?.copyWith(color: AppColors.ink) : t.titleMedium),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({this.icon, required this.label, required this.color, required this.background});

  final IconData? icon;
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
          if (icon != null) ...[Icon(icon, size: 14, color: color), const SizedBox(width: 5)],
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

/// Departure and arrival rows (time, marker, place) on shared centre lines, joined by the route line.
/// Adds "+1" to an arrival on a later day.
class RouteTimeline extends StatelessWidget {
  const RouteTimeline({super.key, required this.ride});

  final Json ride;

  static const _timeWidth = 72.0;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final depart = at(ride['depart_at']).toLocal();
    final arrive = at(ride['arrive_at']).toLocal();
    Widget row(String time, Widget marker, String place, {String? extra}) => Row(
          children: [
            SizedBox(
              width: _timeWidth,
              child: Text.rich(
                TextSpan(
                  text: time,
                  children: [if (extra != null) TextSpan(text: ' $extra', style: t.labelSmall?.copyWith(color: AppColors.muted))],
                ),
                style: t.titleMedium,
              ),
            ),
            marker,
            const SizedBox(width: 12),
            Expanded(child: Text(place, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w500))),
          ],
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row(
          rideTime(depart),
          Container(
            width: 11,
            height: 11,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: AppColors.ink, width: 2)),
          ),
          (ride['origin'] as Json)['name'] as String,
        ),
        Padding(
          padding: const EdgeInsets.only(left: _timeWidth + 4.5),
          child: Container(width: 2, height: 18, color: AppColors.line),
        ),
        row(
          rideTime(arrive),
          Container(width: 11, height: 11, decoration: BoxDecoration(color: AppColors.brand, borderRadius: BorderRadius.circular(2))),
          (ride['destination'] as Json)['name'] as String,
          extra: dayShift(depart, arrive),
        ),
      ],
    );
  }
}
