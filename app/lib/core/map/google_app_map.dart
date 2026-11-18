import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;

import '../theme.dart';
import 'app_map.dart';
import 'geo.dart';

/// Real Google map. Only built when `mapsEnabled` (native keys configured); see [AppMap].
class GoogleAppMap extends StatefulWidget {
  const GoogleAppMap({super.key, this.routes = const [], this.markers = const [], this.onRouteTap, this.followPoint});

  final List<MapRoute> routes;
  final List<MapMarker> markers;
  final void Function(String routeId)? onRouteTap;
  final GeoPoint? followPoint;

  @override
  State<GoogleAppMap> createState() => _GoogleAppMapState();
}

class _GoogleAppMapState extends State<GoogleAppMap> {
  gm.GoogleMapController? _ctrl;

  static gm.LatLng _ll(GeoPoint p) => gm.LatLng(p.lat, p.lng);

  List<GeoPoint> get _allPoints => mapFitPoints(widget.routes, widget.markers, widget.followPoint);

  @override
  void didUpdateWidget(GoogleAppMap old) {
    super.didUpdateWidget(old);
    // Refit whenever the box around routes, markers and the follow point changes: a new route,
    // a marker arriving outside the view, or the followed car leaving it. Moves inside the box
    // leave the camera alone.
    if (boundsOf(_allPoints) != boundsOf(mapFitPoints(old.routes, old.markers, old.followPoint))) {
      _fit(animate: true);
    }
  }

  void _fit({bool animate = false}) {
    final c = _ctrl;
    final b = boundsOf(_allPoints);
    if (c == null || b == null) return;
    final s = b.south, n = b.north, w = b.west, e = b.east;
    final update = n == s && e == w
        ? gm.CameraUpdate.newLatLngZoom(gm.LatLng(n, e), 15)
        : gm.CameraUpdate.newLatLngBounds(gm.LatLngBounds(southwest: gm.LatLng(s, w), northeast: gm.LatLng(n, e)), 48);
    animate ? c.animateCamera(update) : c.moveCamera(update);
  }

  static double _hue(MapMarkerKind k) => switch (k) {
        MapMarkerKind.origin => gm.BitmapDescriptor.hueViolet,
        MapMarkerKind.destination => gm.BitmapDescriptor.hueRed,
        MapMarkerKind.pickup => gm.BitmapDescriptor.hueGreen,
        MapMarkerKind.drop => gm.BitmapDescriptor.hueRose,
        MapMarkerKind.car => gm.BitmapDescriptor.hueOrange,
        MapMarkerKind.me => gm.BitmapDescriptor.hueAzure,
        MapMarkerKind.passenger => gm.BitmapDescriptor.hueYellow,
      };

  @override
  Widget build(BuildContext context) {
    final pts = _allPoints;
    final start = pts.isEmpty ? const GeoPoint(20.59, 78.96) : pts.first;
    final onTap = widget.onRouteTap;
    return gm.GoogleMap(
      initialCameraPosition: gm.CameraPosition(target: _ll(start), zoom: pts.isEmpty ? 4 : 11),
      onMapCreated: (c) {
        _ctrl = c;
        // Bounds need a laid-out map view; wait a frame.
        WidgetsBinding.instance.addPostFrameCallback((_) => _fit());
      },
      myLocationButtonEnabled: false,
      mapToolbarEnabled: false,
      zoomControlsEnabled: false,
      polylines: {
        for (final r in widget.routes)
          gm.Polyline(
            polylineId: gm.PolylineId(r.id),
            points: [for (final p in r.points) _ll(p)],
            color: r.selected ? AppColors.brand : AppColors.muted.withValues(alpha: 0.5),
            width: r.selected ? 6 : 5,
            zIndex: r.selected ? 2 : 1,
            consumeTapEvents: onTap != null,
            onTap: onTap == null ? null : () => onTap(r.id),
          ),
      },
      markers: {
        for (final m in widget.markers)
          gm.Marker(
            markerId: gm.MarkerId(m.id),
            position: _ll(m.point),
            icon: gm.BitmapDescriptor.defaultMarkerWithHue(_hue(m.kind)),
            infoWindow: m.label == null ? gm.InfoWindow.noText : gm.InfoWindow(title: m.label),
            zIndexInt: m.kind == MapMarkerKind.car ? 3 : 1,
          ),
      },
    );
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }
}
