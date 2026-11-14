import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

/// Dark band with a back button, serif title and a muted subtitle, as on the Detail and Results prototypes.
/// Use as the first child of a screen without an AppBar.
class InkHeader extends StatelessWidget {
  const InkHeader({super.key, required this.title, this.subtitle, this.trailing});

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final canPop = Navigator.of(context).canPop();
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
      child: Container(
        color: AppColors.ink,
        padding: EdgeInsets.fromLTRB(canPop ? 4 : 20, MediaQuery.paddingOf(context).top + 8, 12, 18),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (canPop)
              IconButton(
                tooltip: 'Back',
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.chevron_left, size: 30, color: AppColors.paper),
              ),
            if (canPop) const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.headlineSmall?.copyWith(color: AppColors.paper)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(subtitle!, style: t.bodySmall?.copyWith(color: AppColors.mutedOnInk)),
                  ],
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}
