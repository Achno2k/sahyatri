import 'package:flutter/material.dart';

import '../../../core/map/app_map.dart';
import '../../../core/map/geo.dart';
import '../../../core/theme.dart';
import '../data/trip_models.dart';

/// AppMap of one ride: its route line, area or exact points, and live markers.
class TripMap extends StatelessWidget {
  const TripMap({
    super.key,
    required this.polyline,
    this.origin,
    this.destination,
    this.pickup,
    this.drop,
    this.car,
    this.me,
    this.passengers = const [],
    this.height = 200,
    this.follow,
  });

  final String? polyline;

  /// Area points (public); drawn only when the exact point is not known.
  final GeoPoint? origin;
  final GeoPoint? destination;
  final MeetPoint? pickup;
  final MeetPoint? drop;
  final GeoPoint? car;
  final GeoPoint? me;
  final List<LivePassenger> passengers;
  final double? height;
  final GeoPoint? follow;

  @override
  Widget build(BuildContext context) {
    final line = polyline == null || polyline!.isEmpty ? const <GeoPoint>[] : decodePolyline(polyline!);
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.line),
          borderRadius: BorderRadius.circular(14),
        ),
        child: AppMap(
          height: height,
          followPoint: follow,
          routes: [if (line.length > 1) MapRoute(id: 'route', points: line)],
          markers: [
            if (pickup != null)
              MapMarker(id: 'pickup', point: pickup!.point, kind: MapMarkerKind.pickup)
            else if (origin != null)
              MapMarker(id: 'origin', point: origin!, kind: MapMarkerKind.origin),
            if (drop != null)
              MapMarker(id: 'drop', point: drop!.point, kind: MapMarkerKind.drop)
            else if (destination != null)
              MapMarker(id: 'destination', point: destination!, kind: MapMarkerKind.destination),
            for (final p in passengers)
              if (p.point != null) MapMarker(id: 'p-${p.bookingId}', point: p.point!.geo, kind: MapMarkerKind.passenger, label: p.name),
            if (me != null) MapMarker(id: 'me', point: me!, kind: MapMarkerKind.me),
            if (car != null) MapMarker(id: 'car', point: car!, kind: MapMarkerKind.car),
          ],
        ),
      ),
    );
  }
}

GeoPoint? geoOf(Object? placeJson) => placeJson is Map && placeJson['lat'] is num
    ? GeoPoint((placeJson['lat'] as num).toDouble(), (placeJson['lng'] as num).toDouble())
    : null;
