import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';
import 'app_map.dart';
import 'geo.dart';

/// Map stand-in when no Maps key is configured: a cream schematic of the routes and markers,
/// projected to fit, with a "Map preview" caption. Route lines are tappable.
class MapPlaceholder extends StatelessWidget {
  const MapPlaceholder({super.key, this.routes = const [], this.markers = const [], this.onRouteTap, this.followPoint});

  final List<MapRoute> routes;
  final List<MapMarker> markers;
  final void Function(String routeId)? onRouteTap;
  final GeoPoint? followPoint;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final size = Size(c.maxWidth.isFinite ? c.maxWidth : 360, c.maxHeight.isFinite ? c.maxHeight : 220);
      final proj = _Projection.fit(size, [
        for (final r in routes) ...r.points,
        for (final m in markers) m.point,
        ?followPoint,
      ]);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: onRouteTap == null
            ? null
            : (d) {
                final id = _routeAt(d.localPosition, proj);
                if (id != null) onRouteTap!(id);
              },
        child: Stack(children: [
          Positioned.fill(
            child: CustomPaint(painter: _SchematicPainter(routes: routes, markers: markers, proj: proj)),
          ),
          Positioned(
            left: 10,
            bottom: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.card.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.line),
              ),
              child: Text('Map preview', style: Theme.of(context).textTheme.bodySmall),
            ),
          ),
        ]),
      );
    });
  }

  /// Nearest route within 24 px of [p]; selected routes win ties.
  String? _routeAt(Offset p, _Projection proj) {
    String? best;
    var bestD = 24.0;
    for (final r in routes) {
      final pts = r.points.map(proj.toScreen).toList();
      for (var i = 0; i < pts.length; i++) {
        final d = i == 0 ? (p - pts[0]).distance : _segDist(p, pts[i - 1], pts[i]);
        if (d < bestD || (d == bestD && r.selected)) {
          bestD = d;
          best = r.id;
        }
      }
    }
    return best;
  }

  static double _segDist(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }
}

/// Equirectangular fit of a set of points into [size] with padding.
class _Projection {
  _Projection(this.size, this.minLng, this.maxLat, this.kx, this.scale, this.offset);

  factory _Projection.fit(Size size, List<GeoPoint> pts) {
    if (pts.isEmpty) return _Projection(size, 0, 0, 1, 1, Offset.zero);
    var minLat = pts.first.lat, maxLat = minLat, minLng = pts.first.lng, maxLng = minLng;
    for (final p in pts) {
      minLat = math.min(minLat, p.lat);
      maxLat = math.max(maxLat, p.lat);
      minLng = math.min(minLng, p.lng);
      maxLng = math.max(maxLng, p.lng);
    }
    final kx = math.cos((minLat + maxLat) / 2 * math.pi / 180);
    final spanX = (maxLng - minLng) * kx, spanY = maxLat - minLat;
    const pad = 32.0;
    final w = math.max(1.0, size.width - 2 * pad), h = math.max(1.0, size.height - 2 * pad);
    final scale = (spanX == 0 && spanY == 0)
        ? 1.0
        : math.min(spanX == 0 ? double.infinity : w / spanX, spanY == 0 ? double.infinity : h / spanY);
    // Centre the drawing in the box.
    final offset = Offset((size.width - spanX * scale) / 2, (size.height - spanY * scale) / 2);
    return _Projection(size, minLng, maxLat, kx, scale, offset);
  }

  final Size size;
  final double minLng, maxLat, kx, scale;
  final Offset offset;

  Offset toScreen(GeoPoint p) => offset + Offset((p.lng - minLng) * kx * scale, (maxLat - p.lat) * scale);
}

class _SchematicPainter extends CustomPainter {
  _SchematicPainter({required this.routes, required this.markers, required this.proj});

  final List<MapRoute> routes;
  final List<MapMarker> markers;
  final _Projection proj;

  static const _meBlue = Color(0xFF2F6FDE);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = AppColors.paper);
    final grid = Paint()
      ..color = AppColors.lineSoft
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 28) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var y = 0.0; y < size.height; y += 28) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    // Unselected routes underneath, selected on top.
    for (final r in [...routes.where((r) => !r.selected), ...routes.where((r) => r.selected)]) {
      if (r.points.length < 2) continue;
      final path = Path();
      final first = proj.toScreen(r.points.first);
      path.moveTo(first.dx, first.dy);
      for (final p in r.points.skip(1)) {
        final o = proj.toScreen(p);
        path.lineTo(o.dx, o.dy);
      }
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      if (r.selected) {
        canvas.drawPath(path, stroke..color = Colors.white..strokeWidth = 8);
        canvas.drawPath(path, stroke..color = AppColors.brand..strokeWidth = 5);
      } else {
        canvas.drawPath(path, stroke..color = AppColors.muted.withValues(alpha: 0.35)..strokeWidth = 5);
      }
    }

    for (final m in markers) {
      final o = proj.toScreen(m.point);
      _marker(canvas, o, m.kind);
      final label = m.label;
      if (label != null && label.isNotEmpty) _label(canvas, o, label, size);
    }
  }

  void _marker(Canvas canvas, Offset o, MapMarkerKind kind) {
    final fill = Paint();
    final ring = Paint()..color = Colors.white;
    switch (kind) {
      case MapMarkerKind.origin:
      case MapMarkerKind.destination:
        canvas.drawCircle(o, 8, ring);
        canvas.drawCircle(o, 6, fill..color = kind == MapMarkerKind.origin ? AppColors.ink : AppColors.brand);
      case MapMarkerKind.pickup:
      case MapMarkerKind.drop:
        final c = kind == MapMarkerKind.pickup ? AppColors.success : AppColors.brandDark;
        final pin = Path()
          ..moveTo(o.dx, o.dy)
          ..lineTo(o.dx - 7, o.dy - 12)
          ..arcToPoint(Offset(o.dx + 7, o.dy - 12), radius: const Radius.circular(7.5))
          ..close();
        canvas.drawPath(pin, fill..color = c);
        canvas.drawCircle(Offset(o.dx, o.dy - 13), 2.6, ring);
      case MapMarkerKind.car:
        final r = RRect.fromRectAndRadius(Rect.fromCenter(center: o, width: 22, height: 16), const Radius.circular(5));
        canvas.drawRRect(r.inflate(2), ring);
        canvas.drawRRect(r, fill..color = AppColors.ink);
        canvas.drawCircle(o.translate(-5, 0), 2, Paint()..color = AppColors.accentSoft);
        canvas.drawCircle(o.translate(5, 0), 2, Paint()..color = AppColors.accentSoft);
      case MapMarkerKind.me:
        canvas.drawCircle(o, 14, fill..color = _meBlue.withValues(alpha: 0.18));
        canvas.drawCircle(o, 7, ring);
        canvas.drawCircle(o, 5, Paint()..color = _meBlue);
      case MapMarkerKind.passenger:
        canvas.drawCircle(o, 7, ring);
        canvas.drawCircle(o, 5, fill..color = AppColors.accent);
    }
  }

  void _label(Canvas canvas, Offset o, String text, Size size) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(fontFamily: AppFonts.sans, fontSize: 11, color: AppColors.ink, fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: 120);
    final x = (o.dx - tp.width / 2).clamp(2.0, math.max(2.0, size.width - tp.width - 2)).toDouble();
    final y = o.dy + 10 + tp.height > size.height ? o.dy - 26 - tp.height : o.dy + 10;
    tp.paint(canvas, Offset(x, y));
  }

  @override
  bool shouldRepaint(_SchematicPainter old) => old.routes != routes || old.markers != markers || old.proj.size != proj.size;
}
