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
}
