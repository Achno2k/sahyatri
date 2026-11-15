import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../../../core/config.dart';

/// What a provider hands back: its ID token and, for Apple's first sign-in, the user's name.
typedef SocialCredential = ({String idToken, String? name});

/// Native Google / Apple sheets. Both return null when the user cancels.
/// Tests override [socialAuthProvider] with a fake.
abstract interface class SocialAuth {
  /// False when the build has no Google client ID for this platform. The welcome screen then hides
  /// the button: on iOS the native SDK aborts the app (uncatchable) without a client ID and URL scheme.
  bool get googleConfigured;

  Future<SocialCredential?> google(String hashedNonce);
  Future<SocialCredential?> apple(String hashedNonce);
}

final socialAuthProvider = Provider<SocialAuth>((ref) => const PluginSocialAuth());

class PluginSocialAuth implements SocialAuth {
  const PluginSocialAuth();

  @override
  bool get googleConfigured =>
      (defaultTargetPlatform == TargetPlatform.iOS ? googleClientId : googleServerClientId).isNotEmpty;

  @override
  Future<SocialCredential?> google(String hashedNonce) async {
    final g = GoogleSignIn.instance;
    // The plugin only takes a nonce in initialize(); on iOS and Android init just stores
    // it and the client IDs, so calling it before every attempt is safe.
    // Android needs GOOGLE_SERVER_CLIENT_ID (the web client ID); iOS needs GOOGLE_CLIENT_ID.
    await g.initialize(
      clientId: googleClientId.isEmpty ? null : googleClientId,
      serverClientId: googleServerClientId.isEmpty ? null : googleServerClientId,
      nonce: hashedNonce,
    );
    try {
      final token = (await g.authenticate()).authentication.idToken;
      if (token == null) throw StateError('Google returned no ID token');
      return (idToken: token, name: null);
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return null;
      rethrow;
    }
  }

  @override
  Future<SocialCredential?> apple(String hashedNonce) async {
    try {
      final c = await SignInWithApple.getAppleIDCredential(
        scopes: [AppleIDAuthorizationScopes.fullName],
        nonce: hashedNonce,
      );
      final token = c.identityToken;
      if (token == null) throw StateError('Apple returned no identity token');
      final name = [c.givenName, c.familyName].whereType<String>().join(' ').trim();
      return (idToken: token, name: name.isEmpty ? null : name);
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code == AuthorizationErrorCode.canceled) return null;
      rethrow;
    }
  }
}
