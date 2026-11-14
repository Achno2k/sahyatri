import 'package:flutter/material.dart';

import '../../../core/theme.dart';

/// Dark top band from the Verify prototype: optional back/trailing actions, eyebrow, serif title.
class AuthHeader extends StatelessWidget {
  const AuthHeader({super.key, required this.eyebrow, required this.title, this.subtitle, this.leading, this.trailing});

  final String eyebrow;
  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Container(
      color: AppColors.ink,
      padding: EdgeInsets.fromLTRB(24, MediaQuery.paddingOf(context).top + 12, 24, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 40,
            child: Row(children: [?leading, const Spacer(), ?trailing]),
          ),
          const SizedBox(height: 8),
          Text(
            eyebrow,
            style: text.labelSmall?.copyWith(letterSpacing: 2, color: AppColors.accentSoft),
          ),
          const SizedBox(height: 6),
          Text(title, style: text.headlineMedium?.copyWith(color: AppColors.paper)),
          if (subtitle != null) ...[
            const SizedBox(height: 6),
            Text(subtitle!, style: text.bodyMedium?.copyWith(color: AppColors.mutedOnInk)),
          ],
        ],
      ),
    );
  }
}
