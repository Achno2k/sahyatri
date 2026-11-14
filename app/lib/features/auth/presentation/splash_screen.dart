import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/session.dart';
import '../../../core/theme.dart';
import 'brand_mark.dart';

class SplashScreen extends ConsumerWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unreachable = ref.watch(sessionProvider) == AuthStatus.unreachable;
    return Scaffold(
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
              const Text("Couldn't reach Sahyatri", style: TextStyle(color: AppColors.paper, fontSize: 15)),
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
    );
  }
}
