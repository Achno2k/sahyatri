/// Every phase-2a JSON shape the app reads (openapi @ be-trip 7108bb1), parsed in one place.
library;

import '../../../core/map/geo.dart';

typedef Json = Map<String, dynamic>;

/// openapi `TripPhase`.
enum TripPhase {
  notStarted,
  heading,
  inProgress,
  completed,
  cancelled;

  static TripPhase parse(Object? s) => switch (s) {
    'heading' => heading,
    'in_progress' => inProgress,
    'completed' => completed,
    'cancelled' => cancelled,
    _ => notStarted,
  };
}

/// `trip_phase` on a ride (RideSummary); not_started when missing.
TripPhase tripPhaseOf(Map? ride) => TripPhase.parse(ride?['trip_phase']);

/// openapi `LivePoint` (also used for plain `PlacePoint`s, which have no time).
class LivePoint {
  const LivePoint(this.lat, this.lng, {this.accuracyM, this.recordedAt});
  LivePoint.fromJson(Json j)
    : lat = (j['lat'] as num).toDouble(),
      lng = (j['lng'] as num).toDouble(),
      accuracyM = (j['accuracy_m'] as num?)?.toDouble(),
      recordedAt = j['recorded_at'] == null ? null : DateTime.parse(j['recorded_at'] as String);

  final double lat;
  final double lng;
  final double? accuracyM;
  final DateTime? recordedAt;

  GeoPoint get geo => GeoPoint(lat, lng);

  static LivePoint? maybe(Object? j) => j is Map ? LivePoint.fromJson(Json.from(j)) : null;
}

/// openapi `MeetingPoint`: exact pickup or drop. Only the driver and confirmed or completed
/// passengers ever receive one.
class MeetPoint {
  MeetPoint.fromJson(Json j)
    : name = j['name'] as String,
      address = j['address'] as String? ?? '',
      lat = (j['lat'] as num).toDouble(),
      lng = (j['lng'] as num).toDouble(),
      note = j['note'] as String?;

  final String name;
  final String address;
  final double lat;
  final double lng;
  final String? note;

  GeoPoint get point => GeoPoint(lat, lng);

  /// Google Maps search URL for "Open in Maps".
  Uri get mapsUrl => Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');

  static MeetPoint? maybe(Object? j) => j is Map ? MeetPoint.fromJson(Json.from(j)) : null;
}

/// openapi `LivePassenger`: what the driver sees of a confirmed passenger.
class LivePassenger {
  LivePassenger.fromJson(Json j)
    : bookingId = j['booking_id'] as String,
      passengerId = (j['passenger'] as Map)['id'] as String,
      name = (j['passenger'] as Map)['name'] as String,
      seats = j['seats'] as int,
      point = LivePoint.maybe(j['point']);

  LivePassenger._(this.bookingId, this.passengerId, this.name, this.seats, this.point);

  final String bookingId;
  final String passengerId;
  final String name;
  final int seats;

  /// Latest shared position; only while heading.
  final LivePoint? point;

  LivePassenger withPoint(LivePoint p) => LivePassenger._(bookingId, passengerId, name, seats, p);
}

/// GET /rides/{id}/live (openapi `LiveSnapshot`). Follow it with [TripEvent]s from /ws.
class LiveSnapshot {
  LiveSnapshot.fromJson(Json j)
    : rideId = j['ride_id'] as String,
      status = j['status'] as String,
      phase = TripPhase.parse(j['trip_phase']),
      departAt = DateTime.parse(j['depart_at'] as String),
      latestPoint = LivePoint.maybe(j['latest_point']),
      etaS = j['eta_s'] as int?,
      etaTo = j['eta_to'] as String?,
      polyline = j['route_polyline'] as String? ?? '',
      origin = LivePoint.fromJson(Json.from(j['origin'] as Map)),
      destination = LivePoint.fromJson(Json.from(j['destination'] as Map)),
      originName = (j['origin'] as Map)['name'] as String,
      destinationName = (j['destination'] as Map)['name'] as String,
      pickup = MeetPoint.maybe(j['pickup']),
      drop = MeetPoint.maybe(j['drop']),
      passengers = [for (final p in (j['passengers'] as List?) ?? const []) LivePassenger.fromJson(Json.from(p as Map))];

  LiveSnapshot._copy(
    LiveSnapshot s, {
    TripPhase? phase,
    LivePoint? latestPoint,
    int? etaS,
    String? etaTo,
    List<LivePassenger>? passengers,
    bool etaSet = false,
  }) : rideId = s.rideId,
       status = switch (phase) {
         TripPhase.inProgress => 'in_progress',
         TripPhase.completed => 'completed',
         TripPhase.cancelled => 'cancelled',
         _ => s.status,
       },
       phase = phase ?? s.phase,
       departAt = s.departAt,
       latestPoint = latestPoint ?? s.latestPoint,
       etaS = etaSet ? etaS : s.etaS,
       etaTo = etaSet ? etaTo : s.etaTo,
       polyline = s.polyline,
       origin = s.origin,
       destination = s.destination,
       originName = s.originName,
       destinationName = s.destinationName,
       pickup = s.pickup,
       drop = s.drop,
       passengers = passengers ?? s.passengers;

  final String rideId;
  final String status;
  final TripPhase phase;
  final DateTime departAt;

  /// Driver's latest point; null before the first post.
  final LivePoint? latestPoint;

  /// Seconds to [etaTo] (`pickup` or `drop`); null outside heading / in_progress.
  final int? etaS;
  final String? etaTo;
  final String polyline;
  final LivePoint origin;
  final LivePoint destination;
  final String originName;
  final String destinationName;
  final MeetPoint? pickup;
  final MeetPoint? drop;

  /// Driver only; empty for passengers.
  final List<LivePassenger> passengers;

  /// This snapshot with [e] applied. Events for other rides return it unchanged.
  LiveSnapshot apply(TripEvent e) {
    if (e.rideId != rideId) return this;
    return switch (e) {
      RideTripChanged(:final phase) => LiveSnapshot._copy(this, phase: phase),
      RideLocation(:final point, :final etaS, :final etaTo) => LiveSnapshot._copy(
        this,
        latestPoint: point,
        etaS: etaS,
        etaTo: etaTo,
        etaSet: true,
      ),
      PassengerLocation(:final bookingId, :final point) => LiveSnapshot._copy(
        this,
        passengers: [for (final p in passengers) p.bookingId == bookingId ? p.withPoint(point) : p],
      ),
    };
  }
}

/// A /ws frame about a trip.
sealed class TripEvent {
  const TripEvent(this.rideId);
  final String rideId;

  /// Parses one decoded /ws frame; null for frames that are not trip events (e.g. `message`).
  static TripEvent? parse(Json j) {
    final rideId = j['ride_id'];
    if (rideId is! String) return null;
    try {
      return switch (j['type']) {
        'ride_trip' => RideTripChanged(rideId, TripPhase.parse(j['trip_phase'])),
        'ride_location' => RideLocation(
          rideId,
          LivePoint.fromJson(Json.from(j['point'] as Map)),
          j['eta_s'] as int?,
          j['eta_to'] as String?,
        ),
        'passenger_location' => PassengerLocation(
          rideId,
          j['booking_id'] as String,
          j['passenger_id'] as String,
          LivePoint.fromJson(Json.from(j['point'] as Map)),
        ),
        _ => null,
      };
    } catch (_) {
      return null; // malformed: ignore
    }
  }
}

/// openapi `WsRideTrip`: trip_phase changed.
class RideTripChanged extends TripEvent {
  const RideTripChanged(super.rideId, this.phase);
  final TripPhase phase;
}

/// openapi `WsRideLocation`: new latest driver point.
class RideLocation extends TripEvent {
  const RideLocation(super.rideId, this.point, this.etaS, this.etaTo);
  final LivePoint point;
  final int? etaS;
  final String? etaTo;
}

/// openapi `WsPassengerLocation`: new latest passenger point (driver only).
class PassengerLocation extends TripEvent {
  const PassengerLocation(super.rideId, this.bookingId, this.passengerId, this.point);
  final String bookingId;
  final String passengerId;
  final LivePoint point;
}

/// Passenger quick signals from the pickup screen (POST /bookings/{id}/signal).
enum TripSignal {
  here('here', "I'm here"),
  late('late', 'Running late');

  const TripSignal(this.wire, this.label);
  final String wire;
  final String label;
}
