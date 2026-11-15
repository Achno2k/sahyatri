import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/theme.dart';
import '../data/rides_repo.dart';

/// Loading / error-with-retry / data for one provider value.
Widget asyncBody<T>(AsyncValue<T> v, VoidCallback retry, Widget Function(T) data) => switch (v) {
      AsyncData(:final value) => data(value),
      AsyncError(:final error) => Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('$error', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: retry, child: const Text('Try again')),
            ]),
          ),
        ),
      _ => const Center(child: CircularProgressIndicator()),
    };

/// Runs an API write; shows its error in a snackbar. Returns true on success.
Future<bool> runAction(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
    return true;
  } on ApiException catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(e.message)));
    }
    return false;
  }
}

/// From → to, time, and one extra line.
class RideHeader extends StatelessWidget {
  const RideHeader({super.key, required this.ride, this.extra});
  final RideSummary ride;
  final String? extra;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${ride.from} → ${ride.to}', style: t.titleMedium),
      const SizedBox(height: 2),
      Text(rideDateTime(ride.departAt), style: t.bodyMedium),
      if (extra != null) Text(extra!, style: t.bodySmall),
    ]);
  }
}

/// Booking or ride status code as a toned chip: green when settled, peach while waiting, beige otherwise.
class StatusChip extends StatelessWidget {
  const StatusChip(this.status, {super.key});
  final String status;

  static const _good = {'confirmed', 'completed'};
  static const _waiting = {'awaiting_payment', 'pending_approval', 'in_progress'};

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = _good.contains(status)
        ? (AppColors.successSoft, AppColors.success)
        : _waiting.contains(status)
            ? (AppColors.accentSoft.withValues(alpha: 0.22), AppColors.brandDark)
            : (AppColors.lineSoft, AppColors.ink);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Text(
        bookingStatusLabel[status] ?? rideStatusLabel[status] ?? status,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg),
      ),
    );
  }
}

/// Bottom sheet with 1-5 stars and a comment; POSTs /bookings/{id}/rating. Returns true when stored.
Future<bool> showRatingSheet(BuildContext context, {required String bookingId, required String who}) async =>
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      useRootNavigator: true, // cover the tab bar (IOS-10)
      showDragHandle: true,
      builder: (_) => _RatingSheet(bookingId: bookingId, who: who),
    ) ??
    false;

class _RatingSheet extends ConsumerStatefulWidget {
  const _RatingSheet({required this.bookingId, required this.who});
  final String bookingId;
  final String who;

  @override
  ConsumerState<_RatingSheet> createState() => _RatingSheetState();
}

class _RatingSheetState extends ConsumerState<_RatingSheet> {
  int _stars = 0;
  final _comment = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final c = _comment.text.trim();
      await ref.read(ridesRepoProvider).rate(widget.bookingId, _stars, c.isEmpty ? null : c);
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom + MediaQuery.paddingOf(context).bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Rate ${widget.who}', style: t.headlineSmall),
        const SizedBox(height: 4),
        Text('Ratings stay hidden until you both rate, or for 7 days.', style: t.bodySmall),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          for (var i = 1; i <= 5; i++)
            IconButton(
              tooltip: '$i star${i == 1 ? '' : 's'}',
              iconSize: 36,
              color: AppColors.accent,
              icon: Icon(i <= _stars ? Icons.star : Icons.star_border),
              onPressed: () => setState(() => _stars = i),
            ),
        ]),
        const SizedBox(height: 8),
        TextField(
          controller: _comment,
          maxLength: 1000,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(labelText: 'Comment (optional)'),
        ),
        if (_error != null) Text(_error!, style: t.bodySmall?.copyWith(color: AppColors.danger)),
        const SizedBox(height: 12),
        FilledButton(onPressed: _stars == 0 || _saving ? null : _submit, child: const Text('Submit rating')),
      ]),
    );
  }
}
