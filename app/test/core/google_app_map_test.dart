import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter_platform_interface/google_maps_flutter_platform_interface.dart';
import 'package:sahyatri/core/map/app_map.dart';
import 'package:sahyatri/core/map/geo.dart';
import 'package:sahyatri/core/map/google_app_map.dart';

/// Platform fake: records every camera update the real map widget sends.
class _FakeMaps extends GoogleMapsFlutterPlatform {
  final cameras = <CameraUpdate>[];
  final _created = <int>{};

  @override
  Future<void> init(int mapId) async {}
  @override
  Widget buildViewWithConfiguration(int creationId, PlatformViewCreatedCallback onPlatformViewCreated,
      {required MapWidgetConfiguration widgetConfiguration,
      MapConfiguration mapConfiguration = const MapConfiguration(),
      MapObjects mapObjects = const MapObjects()}) {
    if (_created.add(creationId)) scheduleMicrotask(() => onPlatformViewCreated(creationId));
    return const SizedBox.expand();
  }

  @override
  Future<void> moveCamera(CameraUpdate cameraUpdate, {required int mapId}) async => cameras.add(cameraUpdate);
  @override
  Future<void> animateCameraWithConfiguration(CameraUpdate cameraUpdate, CameraUpdateAnimationConfiguration configuration,
          {required int mapId}) async =>
      cameras.add(cameraUpdate);

  @override
  Future<void> updateMapConfiguration(MapConfiguration configuration, {required int mapId}) async {}
  @override
  Future<void> updateMarkers(MarkerUpdates markerUpdates, {required int mapId}) async {}
  @override
  Future<void> updatePolygons(PolygonUpdates polygonUpdates, {required int mapId}) async {}
  @override
  Future<void> updatePolylines(PolylineUpdates polylineUpdates, {required int mapId}) async {}
  @override
  Future<void> updateCircles(CircleUpdates circleUpdates, {required int mapId}) async {}
  @override
  Future<void> updateHeatmaps(HeatmapUpdates heatmapUpdates, {required int mapId}) async {}
  @override
  Future<void> updateTileOverlays({required Set<TileOverlay> newTileOverlays, required int mapId}) async {}
  @override
  Future<void> updateClusterManagers(ClusterManagerUpdates clusterManagerUpdates, {required int mapId}) async {}
  @override
  Future<void> updateGroundOverlays(GroundOverlayUpdates groundOverlayUpdates, {required int mapId}) async {}
  @override
  void dispose({required int mapId}) {}

  @override
  Stream<CameraMoveStartedEvent> onCameraMoveStarted({required int mapId}) => const Stream.empty();
  @override
  Stream<CameraMoveEvent> onCameraMove({required int mapId}) => const Stream.empty();
  @override
  Stream<CameraIdleEvent> onCameraIdle({required int mapId}) => const Stream.empty();
  @override
  Stream<MarkerTapEvent> onMarkerTap({required int mapId}) => const Stream.empty();
  @override
  Stream<InfoWindowTapEvent> onInfoWindowTap({required int mapId}) => const Stream.empty();
  @override
  Stream<MarkerDragStartEvent> onMarkerDragStart({required int mapId}) => const Stream.empty();
  @override
  Stream<MarkerDragEvent> onMarkerDrag({required int mapId}) => const Stream.empty();
  @override
  Stream<MarkerDragEndEvent> onMarkerDragEnd({required int mapId}) => const Stream.empty();
  @override
  Stream<PolylineTapEvent> onPolylineTap({required int mapId}) => const Stream.empty();
  @override
  Stream<PolygonTapEvent> onPolygonTap({required int mapId}) => const Stream.empty();
  @override
  Stream<CircleTapEvent> onCircleTap({required int mapId}) => const Stream.empty();
  @override
  Stream<PointOfInterestTapEvent> onPointOfInterestTap({required int mapId}) => const Stream.empty();
  @override
  Stream<MapTapEvent> onTap({required int mapId}) => const Stream.empty();
  @override
  Stream<MapLongPressEvent> onLongPress({required int mapId}) => const Stream.empty();
  @override
  Stream<ClusterTapEvent> onClusterTap({required int mapId}) => const Stream.empty();
  @override
  Stream<GroundOverlayTapEvent> onGroundOverlayTap({required int mapId}) => const Stream.empty();
}

const pune = GeoPoint(18.5204, 73.8567), mumbai = GeoPoint(19.0760, 72.8777);
const route = MapRoute(id: 'r', points: [GeoPoint(18.530, 73.845), GeoPoint(18.80, 73.40), GeoPoint(19.066, 72.890)]);
const areaMarkers = [
  MapMarker(id: 'o', point: pune, kind: MapMarkerKind.origin),
  MapMarker(id: 'd', point: mumbai, kind: MapMarkerKind.destination),
];

/// The south-west / north-east corners of a newLatLngBounds update, or null for any other kind.
GeoBounds? boundsIn(CameraUpdate u) {
  if (u is! CameraUpdateNewLatLngBounds) return null;
  final b = u.bounds;
  return GeoBounds(south: b.southwest.latitude, west: b.southwest.longitude, north: b.northeast.latitude, east: b.northeast.longitude);
}

void main() {
  late _FakeMaps maps;
  setUp(() => GoogleMapsFlutterPlatform.instance = maps = _FakeMaps());

  Future<void> show(WidgetTester tester, {List<MapMarker> markers = areaMarkers, GeoPoint? follow}) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: GoogleAppMap(routes: const [route], markers: markers, followPoint: follow)),
    ));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('with a follow point the camera still fits the whole route and every marker', (tester) async {
    const car = GeoPoint(18.52, 73.85); // in Pune, Mumbai far away
    await show(tester, follow: car);
    final b = boundsIn(maps.cameras.single);
    expect(b, isNotNull, reason: 'fits bounds, not a zoom-15 close-up on the car: ${maps.cameras.single.toJson()}');
    for (final p in [...route.points, pune, mumbai, car]) {
      expect(b!.contains(p), isTrue, reason: '$p');
    }
  });

  testWidgets('a marker arriving outside the view refits; moves inside the view do not', (tester) async {
    await show(tester);
    expect(maps.cameras, hasLength(1));

    // Car moves along the route (inside the current box): camera left alone.
    await show(tester, follow: const GeoPoint(18.6, 73.6));
    await show(tester, follow: const GeoPoint(18.7, 73.5));
    expect(maps.cameras, hasLength(1));

    // Passenger marker appears north of Mumbai; route and follow point unchanged.
    const far = GeoPoint(19.3, 72.85);
    await show(tester, follow: const GeoPoint(18.7, 73.5), markers: [
      ...areaMarkers,
      const MapMarker(id: 'p', point: far, kind: MapMarkerKind.passenger),
    ]);
    expect(maps.cameras, hasLength(2));
    expect(boundsIn(maps.cameras.last)!.contains(far), isTrue);

    // The followed car leaves the box: refit includes it.
    const gone = GeoPoint(18.2, 74.1);
    await show(tester, follow: gone, markers: [
      ...areaMarkers,
      const MapMarker(id: 'p', point: far, kind: MapMarkerKind.passenger),
    ]);
    expect(maps.cameras, hasLength(3));
    expect(boundsIn(maps.cameras.last)!.contains(gone), isTrue);
  });
}
