import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../application/auth_service.dart';
import 'auth_header.dart';
import 'phone_otp_form.dart';

/// Phone sign-in (also sign-up: the server creates the user on first verify).
class LoginScreen extends ConsumerWidget {
  const LoginScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.read(authServiceProvider);
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AuthHeader(
            leading: IconButton(
              tooltip: 'Back',
              onPressed: () => context.canPop() ? context.pop() : context.go(Routes.welcome),
              icon: const Icon(Icons.arrow_back_ios_new, color: AppColors.paper, size: 20),
            ),
            eyebrow: 'SIGN IN',
            title: 'Continue with your phone',
            subtitle: "We'll text you a 6-digit code.",
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
              child: PhoneOtpForm(send: auth.sendCode, verify: auth.verifyCode),
            ),
          ),
        ],
      ),
    );
  }
}
