/// openapi `Place` (autocomplete) / `PlacePoint` (name, lat, lng: what rides and search send).
class Place {
  const Place({required this.name, required this.lat, required this.lng, this.description = ''});

  final String name;
  final String description;
  final double lat;
  final double lng;

  factory Place.fromJson(Map<String, dynamic> j) =>
      Place(
        name: j['name'] as String,
        description: (j['description'] as String?) ?? '',
        lat: (j['lat'] as num).toDouble(),
        lng: (j['lng'] as num).toDouble(),
      );

  /// As a `PlacePoint`.
  Map<String, dynamic> toJson() => {'name': name, 'lat': lat, 'lng': lng};

  @override
  bool operator ==(Object other) => other is Place && other.name == name && other.lat == lat && other.lng == lng;

  @override
  int get hashCode => Object.hash(name, lat, lng);
}

/// openapi `NearbyPlace` (GET /places/nearby item): pump, station, bus stand near a point.
class NearbySpot {
  const NearbySpot({
    required this.id,
    required this.name,
    required this.address,
    required this.lat,
    required this.lng,
    required this.distanceM,
    this.kind = '',
  });

  final String id;
  final String name;
  final String address;
  final double lat;
  final double lng;
  final int distanceM;
  final String kind;

  factory NearbySpot.fromJson(Map<String, dynamic> j) => NearbySpot(
        id: j['place_id'] as String,
        name: j['name'] as String,
        address: (j['address'] as String?) ?? '',
        lat: (j['lat'] as num).toDouble(),
        lng: (j['lng'] as num).toDouble(),
        distanceM: (j['distance_m'] as num?)?.round() ?? 0,
        kind: (j['kind'] as String?) ?? '',
      );

  /// As a `MeetingPointInput` (RideCreate pickup / drop).
  Map<String, dynamic> toPoint({String? note}) => {
        'name': name,
        'address': address,
        'lat': lat,
        'lng': lng,
        'note': (note == null || note.trim().isEmpty) ? null : note.trim(),
      };
}

/// openapi `RouteOption` (POST /places/route item). [routeId] goes back as RideCreate.route_id (valid 2 h).
class RouteOption {
  const RouteOption({
    required this.routeId,
    required this.distanceM,
    required this.durationS,
    required this.via,
    required this.polyline,
    this.hasTolls,
  });

  final String routeId;
  final int distanceM;
  final int durationS;
  /// Short "via …" text (`summary`).
  final String via;
  final String polyline;

  /// Null when the provider does not say.
  final bool? hasTolls;

  factory RouteOption.fromJson(Map<String, dynamic> j) => RouteOption(
        routeId: j['route_id'] as String,
        distanceM: (j['distance_m'] as num).round(),
        durationS: (j['duration_s'] as num).round(),
        via: (j['summary'] as String?) ?? '',
        polyline: (j['polyline'] as String?) ?? '',
        hasTolls: j['has_tolls'] as bool?,
      );
}
