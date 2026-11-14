import 'package:flutter/material.dart';

import '../../../core/theme.dart';
import 'brand_mark.dart';

/// Signed-out landing. Sign-in options arrive with the auth chunk.
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: AppColors.ink,
      body: SafeArea(child: Padding(padding: EdgeInsets.all(28), child: BrandMark())),
    );
  }
}
