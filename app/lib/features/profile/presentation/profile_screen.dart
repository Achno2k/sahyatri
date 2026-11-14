import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/auth/session.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../data/me_repository.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(meProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: switch (me) {
        AsyncData(:final value) => _Body(me: value),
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
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
      children: [
        Row(children: [
          ProfileAvatar(me: me),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(me.name, style: t.headlineMedium),
              const SizedBox(height: 3),
              Text(rating, style: t.bodyMedium?.copyWith(color: AppColors.muted, fontSize: 13)),
            ]),
          ),
        ]),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SectionLabel('ABOUT ME'),
              const SizedBox(height: 6),
              me.bio == null || me.bio!.isEmpty
                  ? TextButton(
                      style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: Size.zero),
                      onPressed: () => context.go('${Routes.profile}/edit'),
                      child: const Text('Add a short bio'),
                    )
                  : Text(me.bio!, style: t.bodyMedium),
            ]),
          ),
        ),
        const SizedBox(height: 10),
        Card(
          child: Column(children: [
            ListTile(
              leading: const Icon(Icons.phone_outlined),
              title: const Text('Phone'),
              subtitle: Text(me.phone ?? 'Not added'),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Edit profile'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.go('${Routes.profile}/edit'),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.directions_car_outlined),
              title: const Text('Vehicles'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.go('${Routes.profile}/vehicles'),
            ),
          ]),
        ),
        const SizedBox(height: 20),
        OutlinedButton(
          style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
          onPressed: () => _logOut(context, ref),
          child: const Text('Log out'),
        ),
      ],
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
    final placeholder = Text(initials.toUpperCase(), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700));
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
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: AppColors.muted, letterSpacing: 1),
      );
}

/// Yes/no dialog; true when the user confirmed.
Future<bool> confirm(BuildContext context,
    {required String title, required String body, required String action, String cancel = 'Cancel'}) async {
  final ok = await showDialog<bool>(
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
  );
  return ok ?? false;
}
