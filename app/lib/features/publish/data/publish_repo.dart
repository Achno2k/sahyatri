import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../../../core/places/place.dart';
import '../../../core/places/places_repo.dart';
import '../../rides/data/rides_repo.dart';

final publishRepoProvider = Provider((ref) => PublishRepo(ref.watch(apiClientProvider)));

/// Meeting spots near a chosen place, nearest first.
final nearbySpotsProvider = FutureProvider.autoDispose.family<List<NearbySpot>, Place>(
  (ref, p) => ref.watch(placesRepoProvider).nearby(p.lat, p.lng),
);

/// Route alternatives from the pickup spot to the drop spot. Not cached past the route step: route ids expire after 2 h.
final routeOptionsProvider = FutureProvider.autoDispose.family<List<RouteOption>, (NearbySpot, NearbySpot)>(
  (ref, ends) => ref.watch(placesRepoProvider).routes(
        fromLat: ends.$1.lat,
        fromLng: ends.$1.lng,
        toLat: ends.$2.lat,
        toLng: ends.$2.lng,
      ),
);

/// Everything the publish flow chose, as POST /rides wants it.
class RideDraft {
  const RideDraft({
    required this.vehicleId,
    required this.origin,
    required this.destination,
    required this.pickup,
    required this.drop,
    required this.route,
    required this.departAt,
    required this.seats,
    required this.pricePaise,
    required this.mode,
    this.pickupNote,
    this.dropNote,
    this.note,
  });

  final String vehicleId;
  final Place origin;
  final Place destination;
  final NearbySpot pickup;
  final NearbySpot drop;
  final RouteOption route;
  final DateTime departAt;
  final int seats;
  final int pricePaise;
  final String mode;
  final String? pickupNote;
  final String? dropNote;
  final String? note;

  Map<String, dynamic> toJson() => {
        'vehicle_id': vehicleId,
        'origin': origin.toJson(),
        'destination': destination.toJson(),
        'pickup': pickup.toPoint(note: pickupNote),
        'drop': drop.toPoint(note: dropNote),
        'route_id': route.routeId,
        'depart_at': departAt.toUtc().toIso8601String(),
        'seats_total': seats,
        'price_paise': pricePaise,
        'booking_mode': mode,
        'note': (note == null || note!.trim().isEmpty) ? null : note!.trim(),
      };
}

class PublishRepo {
  PublishRepo(this._api);
  final ApiClient _api;

  /// POST /rides -> the created `Ride`.
  Future<RideSummary> publish(RideDraft d) async =>
      RideSummary.fromJson(await _api.post('/rides', data: d.toJson()) as Map<String, dynamic>);
}

