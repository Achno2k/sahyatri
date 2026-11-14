import 'package:flutter/material.dart';

import '../../../core/theme.dart';

/// Tabs not built yet show their name and one line.
class PlaceholderTab extends StatelessWidget {
  const PlaceholderTab({super.key, required this.title, required this.note});

  final String title;
  final String note;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Coming soon', style: t.headlineSmall),
              const SizedBox(height: 8),
              Text(note, style: t.bodyMedium?.copyWith(color: AppColors.muted), textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}
