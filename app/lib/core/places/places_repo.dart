import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';
import 'place.dart';

final placesRepoProvider = Provider((ref) => PlacesRepo(ref.watch(apiClientProvider)));

class PlacesRepo {
  PlacesRepo(this._api);
  final ApiClient _api;

  /// GET /places/autocomplete?q= (q at least 2 chars) -> `{items: [Place]}`.
  Future<List<Place>> autocomplete(String q) async {
    final body = await _api.get('/places/autocomplete', query: {'q': q}) as Map<String, dynamic>;
    return [for (final p in body['items'] as List) Place.fromJson(p as Map<String, dynamic>)];
  }

  /// GET /places/nearby?lat=&lng= -> `{items: [NearbyPlace]}`, nearest first.
  Future<List<NearbySpot>> nearby(double lat, double lng) async {
    final body = await _api.get('/places/nearby', query: {'lat': lat, 'lng': lng}) as Map<String, dynamic>;
    final items = [for (final p in body['items'] as List) NearbySpot.fromJson(p as Map<String, dynamic>)];
    return items..sort((a, b) => a.distanceM.compareTo(b.distanceM));
  }

  /// POST /places/route {from: pickup, to: drop} -> `{items: [RouteOption]}`, up to three.
  Future<List<RouteOption>> routes({required double fromLat, required double fromLng, required double toLat, required double toLng}) async {
    final body = await _api.post('/places/route', data: {
      'from': {'lat': fromLat, 'lng': fromLng},
      'to': {'lat': toLat, 'lng': toLng},
    }) as Map<String, dynamic>;
    return [for (final r in body['items'] as List) RouteOption.fromJson(r as Map<String, dynamic>)].take(3).toList();
  }
}
