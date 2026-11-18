import 'dart:math' as math;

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

  List<GeoPoint> get _allPoints => [
        for (final r in widget.routes) ...r.points,
        for (final m in widget.markers) m.point,
        ?widget.followPoint,
      ];

  @override
  void didUpdateWidget(GoogleAppMap old) {
    super.didUpdateWidget(old);
    final f = widget.followPoint;
    if (f != null && f != old.followPoint) {
      _ctrl?.animateCamera(gm.CameraUpdate.newLatLng(_ll(f)));
    } else if (f == null && !_sameRoutes(old.routes, widget.routes)) {
      _fit();
    }
  }

  static bool _sameRoutes(List<MapRoute> a, List<MapRoute> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id || a[i].points.length != b[i].points.length) return false;
    }
    return true;
  }

  void _fit() {
    final c = _ctrl;
    final pts = _allPoints;
    if (c == null || pts.isEmpty) return;
    if (pts.length == 1 || widget.followPoint != null) {
      c.moveCamera(gm.CameraUpdate.newLatLngZoom(_ll(widget.followPoint ?? pts.first), 15));
      return;
    }
    var s = pts.first.lat, n = s, w = pts.first.lng, e = w;
    for (final p in pts) {
      s = math.min(s, p.lat);
      n = math.max(n, p.lat);
      w = math.min(w, p.lng);
      e = math.max(e, p.lng);
    }
    if (n == s && e == w) {
      c.moveCamera(gm.CameraUpdate.newLatLngZoom(gm.LatLng(n, e), 15));
      return;
    }
    c.moveCamera(gm.CameraUpdate.newLatLngBounds(
      gm.LatLngBounds(southwest: gm.LatLng(s, w), northeast: gm.LatLng(n, e)),
      48,
    ));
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
    final start = widget.followPoint ?? (pts.isEmpty ? const GeoPoint(20.59, 78.96) : pts.first);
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
