import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/session.dart';
import '../../../core/theme.dart';
import 'brand_mark.dart';

class SplashScreen extends ConsumerWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unreachable = ref.watch(sessionProvider) == AuthStatus.unreachable;
    // Light status bar icons on the ink background (IOS-01).
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
      backgroundColor: AppColors.ink,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BrandMark(),
            const SizedBox(height: 32),
            if (!unreachable)
              const CircularProgressIndicator(color: AppColors.accent)
            else ...[
              Text("Couldn't reach Sahyatri", style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: AppColors.paper)),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => ref.read(sessionProvider.notifier).restore(),
                style: TextButton.styleFrom(foregroundColor: AppColors.accentSoft),
                child: const Text('Try again'),
              ),
            ],
          ],
        ),
      ),
    ),
    );
  }
}
