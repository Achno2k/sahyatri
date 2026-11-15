import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/auth/session.dart';
import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../data/me_repository.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(meProvider);
    // No app bar here, so set dark status bar icons on the paper background (else the ink pages' light style stays).
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark.copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
        body: switch (me) {
          AsyncValue(hasValue: true, :final value?) => _Body(me: value), // keeps showing during pull-to-refresh
          AsyncError(:final error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text('$error', textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  OutlinedButton(onPressed: () => ref.invalidate(meProvider), child: const Text('Try again')),
                ]),
              ),
            ),
          _ => const Center(child: CircularProgressIndicator()),
        },
      ),
    );
  }
}

class _Body extends ConsumerWidget {
  const _Body({required this.me});
  final Me me;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final rating = me.ratingAvg == null
        ? 'No ratings yet'
        : '${me.ratingAvg!.toStringAsFixed(1)} ★ · ${me.ratingCount} ${me.ratingCount == 1 ? 'rating' : 'ratings'}';
    final noBio = me.bio == null || me.bio!.isEmpty;
    Widget row(IconData icon, String title, {String? subtitle, VoidCallback? onTap}) => ListTile(
          leading: Icon(icon, color: AppColors.muted),
          title: Text(title, style: t.titleSmall),
          subtitle: subtitle == null ? null : Text(subtitle, style: t.bodySmall),
          trailing: onTap == null ? null : const Icon(Icons.chevron_right, color: AppColors.muted),
          onTap: onTap,
        );
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(meProvider),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, MediaQuery.paddingOf(context).top + 24, 16, 24),
        children: [
          Row(children: [
            ProfileAvatar(me: me),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(me.name, style: t.headlineMedium),
                const SizedBox(height: 3),
                Text(rating, style: t.bodyMedium?.copyWith(color: AppColors.muted)),
              ]),
            ),
          ]),
          const SizedBox(height: 20),
          if (noBio)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.accentSoft.withValues(alpha: 0.22),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Complete your profile', style: t.titleMedium?.copyWith(color: AppColors.brandDark)),
                const SizedBox(height: 4),
                Text('A few lines about you help drivers and co-travellers say yes.', style: t.bodySmall?.copyWith(color: AppColors.ink)),
                const SizedBox(height: 8),
                TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 40),
                    foregroundColor: AppColors.brandDark,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => context.go('${Routes.profile}/edit'),
                  child: const Text('Add a short bio →'),
                ),
              ]),
            )
          else
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const SectionLabel('ABOUT ME'),
                  const SizedBox(height: 8),
                  Text(me.bio!, style: t.bodyMedium),
                ]),
              ),
            ),
          const SizedBox(height: 20),
          const Padding(padding: EdgeInsets.only(left: 4), child: SectionLabel('ACCOUNT')),
          const SizedBox(height: 10),
          Card(
            child: Column(children: [
              row(Icons.phone_outlined, 'Phone', subtitle: me.phone == null ? 'Not added' : phoneText(me.phone!)),
              const Divider(height: 1),
              row(Icons.edit_outlined, 'Edit profile', onTap: () => context.go('${Routes.profile}/edit')),
              const Divider(height: 1),
              row(Icons.directions_car_outlined, 'Vehicles', onTap: () => context.go('${Routes.profile}/vehicles')),
            ]),
          ),
          const SizedBox(height: 24),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
            onPressed: () => _logOut(context, ref),
            icon: const Icon(Icons.logout, size: 18),
            label: const Text('Log out'),
          ),
        ],
      ),
    );
  }

  Future<void> _logOut(BuildContext context, WidgetRef ref) async {
    final ok = await confirm(context, title: 'Log out?', body: 'You will need to sign in again.', action: 'Log out');
    if (ok) await ref.read(sessionProvider.notifier).signOut(); // the router moves to /welcome
  }
}

/// Photo or initials; tap to change the photo.
class ProfileAvatar extends ConsumerStatefulWidget {
  const ProfileAvatar({super.key, required this.me});
  final Me me;

  @override
  ConsumerState<ProfileAvatar> createState() => _ProfileAvatarState();
}

class _ProfileAvatarState extends ConsumerState<ProfileAvatar> {
  bool _busy = false;

  Future<void> _change() async {
    setState(() => _busy = true);
    try {
      await ref.read(meProvider.notifier).changePhoto();
    } on Exception catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(_message(e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.me.photoUrl;
    final initials = widget.me.name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).take(2).map((w) => w[0]).join();
    final placeholder = Text(initials.toUpperCase(), style: Theme.of(context).textTheme.headlineSmall);
    return Semantics(
      button: true,
      label: 'Change photo',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: _busy ? null : _change,
        child: Stack(clipBehavior: Clip.none, children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.accent,
              border: Border.all(color: AppColors.ink, width: 3),
            ),
            alignment: Alignment.center,
            child: _busy
                ? const CircularProgressIndicator(color: AppColors.ink)
                : url == null
                    ? placeholder
                    // photo_url can point at a missing object after a failed upload: fall back to initials.
                    : ClipOval(
                        child: Image.network(url, width: 70, height: 70, fit: BoxFit.cover, errorBuilder: (_, _, _) => placeholder),
                      ),
          ),
          Positioned(
            right: -4,
            bottom: -4,
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.ink,
                border: Border.all(color: AppColors.paper, width: 2),
              ),
              child: const Icon(Icons.photo_camera, size: 14, color: Colors.white),
            ),
          ),
        ]),
      ),
    );
  }
}

String _message(Object e) => switch (e) {
      PhotoRejected(:final message) => message,
      ApiException(:final message) => message,
      _ => 'Could not change the photo. Try again.',
    };

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: AppColors.muted, letterSpacing: 1.4),
      );
}

/// Yes/no dialog; true when the user confirmed.
Future<bool> confirm(BuildContext context,
    {required String title, required String body, required String action, String cancel = 'Cancel'}) async {
  // Cupertino alert on iOS, Material elsewhere (IOS-09).
  final ios = Theme.of(context).platform == TargetPlatform.iOS;
  final ok = await (ios
      ? showCupertinoDialog<bool>(
          context: context,
          builder: (c) => CupertinoAlertDialog(
            title: Text(title),
            content: Text(body),
            actions: [
              CupertinoDialogAction(onPressed: () => Navigator.pop(c, false), child: Text(cancel)),
              CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(c, true), child: Text(action)),
            ],
          ),
        )
      : showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(title),
            content: Text(body),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: Text(cancel)),
              TextButton(
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                onPressed: () => Navigator.pop(c, true),
                child: Text(action),
              ),
            ],
          ),
        ));
  return ok ?? false;
}
