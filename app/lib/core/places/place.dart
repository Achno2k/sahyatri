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
