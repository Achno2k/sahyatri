import 'package:flutter/material.dart';

import '../config.dart';
import 'geo.dart';
import 'google_app_map.dart';
import 'map_placeholder.dart';

enum MapMarkerKind { origin, destination, pickup, drop, car, me, passenger }

class MapMarker {
  const MapMarker({required this.id, required this.point, required this.kind, this.label});
  final String id;
  final GeoPoint point;
  final MapMarkerKind kind;
  final String? label;
}

class MapRoute {
  const MapRoute({required this.id, required this.points, this.selected = true});
  final String id;
  final List<GeoPoint> points;
  final bool selected;
}

/// Everything the camera (or placeholder) must keep in view: all route points, all markers and the
/// follow point. Route lines may be trimmed (area view), so markers are never assumed to sit on them.
List<GeoPoint> mapFitPoints(List<MapRoute> routes, List<MapMarker> markers, [GeoPoint? followPoint]) => [
      for (final r in routes) ...r.points,
      for (final m in markers) m.point,
      ?followPoint,
    ];

/// The one map widget. Real Google map when [mapsEnabled], else [MapPlaceholder]: a schematic
/// drawing of the same routes and markers. Never needs a key to render.
class AppMap extends StatelessWidget {
  const AppMap({
    super.key,
    this.routes = const [],
    this.markers = const [],
    this.onRouteTap,
    this.height,
    this.followPoint,
  });

  final List<MapRoute> routes;
  final List<MapMarker> markers;

  /// Called with a [MapRoute.id] when the user taps a route line.
  final void Function(String routeId)? onRouteTap;

  /// Fixed height; null fills the parent (220 when the parent is unbounded).
  final double? height;

  /// When set, the camera keeps this point in view (live car / own position).
  final GeoPoint? followPoint;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final h = height ?? (c.hasBoundedHeight ? c.maxHeight : 220.0);
      final map = mapsEnabled
          ? GoogleAppMap(routes: routes, markers: markers, onRouteTap: onRouteTap, followPoint: followPoint)
          : MapPlaceholder(routes: routes, markers: markers, onRouteTap: onRouteTap, followPoint: followPoint);
      return SizedBox(height: h, width: double.infinity, child: map);
    });
  }
}
