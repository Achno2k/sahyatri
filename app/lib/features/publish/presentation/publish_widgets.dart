import 'package:flutter/material.dart';

import '../../../core/map/app_map.dart';
import '../../../core/map/geo.dart';
import '../../../core/places/place.dart';
import '../../../core/theme.dart';

/// "600 m" / "1.2 km" / "148 km".
String distanceText(int m) => m < 1000
    ? '${(m / 10).round() * 10} m'
    : m < 10000
        ? '${(m / 1000).toStringAsFixed(1)} km'
        : '${(m / 1000).round()} km';

/// "45 min" / "4 h 50 min" / "5 h".
String durationText(int seconds) {
  final mins = (seconds / 60).round(), h = mins ~/ 60, m = mins % 60;
  if (h == 0) return '$m min';
  return m == 0 ? '$h h' : '$h h $m min';
}

/// "05:30" from minutes after midnight.
String hhmm(int mins) => '${(mins ~/ 60).toString().padLeft(2, '0')}:${(mins % 60).toString().padLeft(2, '0')}';

/// "4 h 50 min · Tolls" over "270 km · via NH 48".
String routeTitle(RouteOption r) => [
      durationText(r.durationS),
      if (r.hasTolls != null) r.hasTolls! ? 'Tolls' : 'No tolls',
    ].join(' · ');
String routeSubtitle(RouteOption r) => [
      distanceText(r.distanceM),
      if (r.via.isNotEmpty) r.via.startsWith('via ') ? r.via : 'via ${r.via}',
    ].join(' · ');

/// Serif step question with an optional muted line under it.
class StepTitle extends StatelessWidget {
  const StepTitle(this.title, {super.key, this.body});
  final String title;
  final String? body;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: t.headlineMedium),
        if (body != null) ...[
          const SizedBox(height: 8),
          Text(body!, style: t.bodyMedium?.copyWith(color: AppColors.muted)),
        ],
      ],
    );
  }
}

/// One radio choice on a white card: brand border and filled radio when selected (Publish prototype).
class ChoiceTile extends StatelessWidget {
  const ChoiceTile({super.key, required this.title, this.subtitle, this.lines = const [], required this.selected, required this.onTap});
  final String title;
  final String? subtitle;

  /// Bullet points under the title (booking modes).
  final List<String> lines;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: AppColors.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: selected ? AppColors.brand : AppColors.line, width: selected ? 2 : 1),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: EdgeInsets.all(selected ? 13 : 14),
            child: Row(
              crossAxisAlignment: lines.isEmpty ? CrossAxisAlignment.center : CrossAxisAlignment.start,
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: selected ? AppColors.brand : AppColors.muted.withValues(alpha: 0.5), width: selected ? 7 : 2),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: t.titleMedium?.copyWith(fontSize: 15)),
                      if (subtitle != null) ...[const SizedBox(height: 3), Text(subtitle!, style: t.bodySmall?.copyWith(fontSize: 12.5))],
                      for (final l in lines) ...[const SizedBox(height: 4), Text('•  $l', style: t.bodySmall?.copyWith(fontSize: 12.5))],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Route alternatives on the map with [selected] drawn on top, pickup and drop marked; tapping a line picks it.
class RouteMapSlot extends StatelessWidget {
  const RouteMapSlot({
    super.key,
    required this.routes,
    required this.selected,
    required this.onSelect,
    required this.pickup,
    required this.drop,
    this.height = 190,
  });
  final List<RouteOption> routes;
  final int selected;
  final ValueChanged<int> onSelect;
  final NearbySpot pickup;
  final NearbySpot drop;
  final double height;

  @override
  Widget build(BuildContext context) {
    // Unselected first so the chosen line is painted last, on top.
    final order = [for (var i = 0; i < routes.length; i++) if (i != selected) i, if (selected < routes.length) selected];
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: AppMap(
        height: height,
        routes: [
          for (final i in order)
            MapRoute(id: routes[i].routeId, points: decodePolyline(routes[i].polyline), selected: i == selected),
        ],
        markers: [
          MapMarker(id: 'pickup', point: GeoPoint(pickup.lat, pickup.lng), kind: MapMarkerKind.pickup, label: pickup.name),
          MapMarker(id: 'drop', point: GeoPoint(drop.lat, drop.lng), kind: MapMarkerKind.drop, label: drop.name),
        ],
        onRouteTap: (id) {
          final i = routes.indexWhere((r) => r.routeId == id);
          if (i >= 0) onSelect(i);
        },
      ),
    );
  }
}

/// Loading, error with retry, or empty states for a list that comes from the API.
class LoadState extends StatelessWidget {
  const LoadState.loading({super.key})
      : message = null,
        onRetry = null;
  const LoadState.message(this.message, {super.key, this.onRetry});
  final String? message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: message == null
              ? const CircularProgressIndicator()
              : Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(message!, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.muted)),
                  if (onRetry != null) ...[
                    const SizedBox(height: 10),
                    OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
                  ],
                ]),
        ),
      );
}

/// "LABEL" over a value, a row of the review card. Tapping it goes back to that step.
class ReviewRow extends StatelessWidget {
  const ReviewRow({super.key, required this.label, required this.value, this.detail, this.onTap});
  final String label;
  final String value;
  final String? detail;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 86, child: Text(label, style: t.bodySmall)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(value, style: t.titleSmall),
                  if (detail != null && detail!.isNotEmpty) Text(detail!, style: t.bodySmall),
                ],
              ),
            ),
            if (onTap != null) const Icon(Icons.chevron_right, size: 18, color: AppColors.muted),
          ],
        ),
      ),
    );
  }
}
