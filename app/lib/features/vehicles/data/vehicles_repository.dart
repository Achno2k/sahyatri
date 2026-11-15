import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

class Vehicle {
  Vehicle.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        make = j['make'] as String,
        model = j['model'] as String,
        color = j['color'] as String,
        plate = j['plate'] as String,
        passengerSeats = j['passenger_seats'] as int;

  final String id;
  final String make;
  final String model;
  final String color;
  final String plate;
  final int passengerSeats;
}

final vehiclesProvider = AsyncNotifierProvider.autoDispose<VehiclesController, List<Vehicle>>(VehiclesController.new);

/// Own vehicles. Mutations throw [ApiException] and update the list from the response.
class VehiclesController extends AutoDisposeAsyncNotifier<List<Vehicle>> {
  ApiClient get _api => ref.read(apiClientProvider);

  @override
  Future<List<Vehicle>> build() async {
    final body = (await _api.get('/vehicles')) as Map<String, dynamic>;
    return [for (final v in body['items'] as List) Vehicle.fromJson(v as Map<String, dynamic>)];
  }

  /// Applies [f] to the loaded list. Waits for the first load so a mutation never replaces a list still in flight;
  /// if that load failed, reloads instead.
  Future<void> _update(List<Vehicle> Function(List<Vehicle>) f) async {
    try {
      state = AsyncData(f(await future));
    } on Object {
      ref.invalidateSelf();
    }
  }

  Future<void> add(Map<String, dynamic> fields) async {
    final v = Vehicle.fromJson((await _api.post('/vehicles', data: fields)) as Map<String, dynamic>);
    await _update((l) => [for (final o in l) if (o.id != v.id) o, v]);
  }

  Future<void> edit(String id, Map<String, dynamic> fields) async {
    final v = Vehicle.fromJson((await _api.patch('/vehicles/$id', data: fields)) as Map<String, dynamic>);
    await _update((l) => [for (final o in l) o.id == id ? v : o]);
  }

  Future<void> remove(String id) async {
    await _api.delete('/vehicles/$id');
    await _update((l) => [for (final o in l) if (o.id != id) o]);
  }
}
