import 'package:flutter/material.dart';

import '../../../core/theme.dart';

/// Two-arc logo plus wordmark, as on the welcome prototype.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.tagline = true, this.compact = false});

  final bool tagline;

  /// Smaller logo and wordmark for screen headers.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CustomPaint(size: compact ? const Size(34, 21) : const Size(48, 30), painter: const _ArcsPainter()),
        SizedBox(width: compact ? 8 : 12),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Sahyatri',
              style: TextStyle(
                fontFamily: AppFonts.serif,
                fontSize: compact ? 22 : 30,
                fontWeight: FontWeight.w700,
                fontVariations: [FontVariation.weight(700)],
                letterSpacing: -0.5,
                height: 1,
                color: AppColors.paper,
              ),
            ),
            if (tagline) ...[
              const SizedBox(height: 4),
              const Text('CARPOOL', style: TextStyle(fontSize: 10, letterSpacing: 2.4, color: AppColors.mutedOnInk)),
            ],
          ],
        ),
      ],
    );
  }
}

class _ArcsPainter extends CustomPainter {
  const _ArcsPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 40, size.height / 24);
    Paint stroke(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(Path()..moveTo(3, 21)..quadraticBezierTo(11, 6, 20, 12), stroke(AppColors.paper));
    canvas.drawPath(Path()..moveTo(20, 12)..quadraticBezierTo(29, 6, 37, 21), stroke(AppColors.accent));
    canvas.drawCircle(const Offset(13, 5.5), 2.6, Paint()..color = AppColors.paper);
    canvas.drawCircle(const Offset(27, 5.5), 2.6, Paint()..color = AppColors.accent);
  }

  @override
  bool shouldRepaint(_ArcsPainter oldDelegate) => false;
}
