import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme.dart';
import '../data/trip_models.dart';

/// Muted line with a lock icon ("The exact spot unlocks…").
class LockNote extends StatelessWidget {
  const LockNote(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.lock_outline, size: 16, color: AppColors.muted),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: t.bodySmall?.copyWith(color: AppColors.muted)),
        ),
      ],
    );
  }
}

/// Opens [point] in the phone's maps app (Google Maps URL).
class OpenInMapsButton extends StatelessWidget {
  const OpenInMapsButton({super.key, required this.point});
  final MeetPoint point;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    style: TextButton.styleFrom(padding: EdgeInsets.zero),
    onPressed: () async {
      final ok = await launchUrl(point.mapsUrl, mode: LaunchMode.externalApplication).catchError((_) => false);
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't open a maps app.")));
      }
    },
    icon: const Icon(Icons.map_outlined, size: 18),
    label: const Text('Open in Maps'),
  );
}

/// "7 min" / "1 h 5 min" from seconds.
String etaText(int seconds) {
  final m = (seconds / 60).ceil();
  if (m < 60) return '$m min';
  return '${m ~/ 60} h${m % 60 == 0 ? '' : ' ${m % 60} min'}';
}

/// "350 m" / "4.2 km".
String distanceText(double meters) => meters < 1000 ? '${(meters / 10).round() * 10} m' : '${(meters / 1000).toStringAsFixed(1)} km';
