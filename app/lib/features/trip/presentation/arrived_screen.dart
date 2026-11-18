import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/ink_header.dart';
import '../../rides/data/rides_repo.dart';
import '../../rides/presentation/widgets.dart' show asyncBody, showRatingSheet;

/// Routes.arrived(bookingId): the trip has ended. Then the existing rating sheet.
class ArrivedScreen extends ConsumerWidget {
  const ArrivedScreen({super.key, required this.bookingId});
  final String bookingId;

  void _refresh(WidgetRef ref) {
    ref.invalidate(bookingProvider(bookingId));
    ref.invalidate(myBookingsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const InkHeader(title: 'Pahunch gaye'),
          Expanded(
            child: asyncBody(ref.watch(bookingProvider(bookingId)), () => _refresh(ref), (b) {
              final owner = b.ride.driverName;
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 32, 16, 24),
                children: [
                  Center(
                    child: Container(
                      width: 72,
                      height: 72,
                      decoration: const BoxDecoration(color: AppColors.successSoft, shape: BoxShape.circle),
                      child: const Icon(Icons.flag_outlined, color: AppColors.success, size: 36),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('You have arrived in ${b.ride.to}', style: t.headlineMedium, textAlign: TextAlign.center),
                  const SizedBox(height: 6),
                  Text(
                    '${rideDate(b.ride.departAt)} · ${b.ride.from} → ${b.ride.to} with $owner',
                    style: t.bodyMedium?.copyWith(color: AppColors.muted),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 28),
                  if (b.canRate)
                    FilledButton(
                      onPressed: () async {
                        if (await showRatingSheet(context, bookingId: b.id, who: owner)) _refresh(ref);
                      },
                      child: Text('Rate $owner'),
                    )
                  else if (b.myStars != null)
                    Text(
                      'You rated $owner ${b.myStars} ★',
                      textAlign: TextAlign.center,
                      style: t.bodyMedium?.copyWith(color: AppColors.muted),
                    ),
                  const SizedBox(height: 10),
                  OutlinedButton(onPressed: () => context.go(Routes.rides), child: const Text('Done')),
                ],
              );
            }),
          ),
        ],
      ),
    );
  }
}
