import 'dart:math' as math;

class GeoPoint {
  const GeoPoint(this.lat, this.lng);
  final double lat, lng;

  @override
  bool operator ==(Object other) => other is GeoPoint && other.lat == lat && other.lng == lng;

  @override
  int get hashCode => Object.hash(lat, lng);

  @override
  String toString() => 'GeoPoint($lat, $lng)';
}

/// Decodes a Google encoded polyline (precision 5).
List<GeoPoint> decodePolyline(String encoded) {
  final out = <GeoPoint>[];
  var i = 0, lat = 0, lng = 0;
  int next() {
    var shift = 0, result = 0, b = 0;
    do {
      if (i >= encoded.length) throw const FormatException('truncated polyline');
      b = encoded.codeUnitAt(i++) - 63;
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20);
    return (result & 1) != 0 ? ~(result >> 1) : result >> 1;
  }

  try {
    while (i < encoded.length) {
      lat += next();
      lng += next();
      out.add(GeoPoint(lat / 1e5, lng / 1e5));
    }
  } on FormatException {
    // Malformed tail: keep what decoded cleanly.
  }
  return out;
}

/// Great-circle distance (haversine), metres.
double distanceMeters(GeoPoint a, GeoPoint b) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(b.lat - a.lat), dLng = rad(b.lng - a.lng);
  final h = math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(a.lat)) * math.cos(rad(b.lat)) * math.pow(math.sin(dLng / 2), 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(h)));
}

class GeoBounds {
  const GeoBounds({required this.south, required this.west, required this.north, required this.east});
  final double south, west, north, east;

  bool contains(GeoPoint p) => p.lat >= south && p.lat <= north && p.lng >= west && p.lng <= east;

  @override
  bool operator ==(Object other) =>
      other is GeoBounds && other.south == south && other.west == west && other.north == north && other.east == east;

  @override
  int get hashCode => Object.hash(south, west, north, east);
}

/// Smallest box holding every point; null when empty.
GeoBounds? boundsOf(Iterable<GeoPoint> points) {
  final it = points.iterator;
  if (!it.moveNext()) return null;
  var s = it.current.lat, n = s, w = it.current.lng, e = w;
  while (it.moveNext()) {
    final p = it.current;
    if (p.lat < s) s = p.lat;
    if (p.lat > n) n = p.lat;
    if (p.lng < w) w = p.lng;
    if (p.lng > e) e = p.lng;
  }
  return GeoBounds(south: s, west: w, north: n, east: e);
}
