import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../application/auth_service.dart';
import '../data/social_auth.dart';
import 'brand_mark.dart';

/// Signed-out landing: phone, Google and (iOS only) Apple sign-in.
class WelcomeScreen extends ConsumerStatefulWidget {
  const WelcomeScreen({super.key});

  @override
  ConsumerState<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends ConsumerState<WelcomeScreen> {
  bool _busy = false;

  Future<void> _social(Future<void> Function() signIn, String provider) async {
    setState(() => _busy = true);
    try {
      await signIn();
    } on ApiException catch (e) {
      _show(authErrorText(e));
    } catch (_) {
      _show("Couldn't sign in with $provider. Please try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final auth = ref.read(authServiceProvider);
    // Light status bar icons on the ink background (IOS-01).
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
      backgroundColor: AppColors.ink,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(28, 32, 28, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const BrandMark(),
                    const SizedBox(height: 36),
                    Text(
                      'Share the drive. Split the cost.',
                      style: text.headlineLarge?.copyWith(color: AppColors.paper),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Intercity carpools across India with people going your way.',
                      style: text.bodyLarge?.copyWith(color: AppColors.mutedOnInk),
                    ),
                    const SizedBox(height: 28),
                    for (final p in const [
                      'Find a seat on rides between cities',
                      'Offer the empty seats in your car',
                      'Chat with the owner before you book',
                    ])
                      _Point(p),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 20, 28, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton(
                    onPressed: _busy ? null : () => context.push(Routes.login),
                    child: const Text('Continue with phone'),
                  ),
                  if (ref.read(socialAuthProvider).googleConfigured) ...[
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _social(auth.google, 'Google'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.paper,
                        side: const BorderSide(color: AppColors.inkBorder),
                      ),
                      child: const Text('Continue with Google'),
                    ),
                  ],
                  if (defaultTargetPlatform == TargetPlatform.iOS) ...[
                    const SizedBox(height: 12),
                    SignInWithAppleButton(
                      text: 'Continue with Apple',
                      height: 54,
                      style: SignInWithAppleButtonStyle.white,
                      borderRadius: const BorderRadius.all(Radius.circular(14)),
                      onPressed: _busy ? () {} : () => _social(auth.apple, 'Apple'),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    'Cost-sharing carpool. Car owners share fuel, tolls and running costs, never a fare.',
                    textAlign: TextAlign.center,
                    style: text.bodySmall?.copyWith(fontSize: 11, color: AppColors.mutedOnInk),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
    );
  }
}

class _Point extends StatelessWidget {
  const _Point(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: AppColors.inkRaised, borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          const Icon(Icons.check_circle, size: 22, color: AppColors.accentSoft),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: AppColors.paper)),
          ),
        ],
      ),
    );
  }
}
