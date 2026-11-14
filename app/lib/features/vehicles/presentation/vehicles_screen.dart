import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/ink_header.dart';
import '../../profile/presentation/profile_screen.dart' show confirm;
import '../data/vehicles_repository.dart';

const vehiclesPath = '${Routes.profile}/vehicles';

class VehiclesScreen extends ConsumerWidget {
  const VehiclesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vehicles = ref.watch(vehiclesProvider);
    final t = Theme.of(context).textTheme;
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        elevation: 0,
        highlightElevation: 0,
        onPressed: () => context.go('$vehiclesPath/add'),
        icon: const Icon(Icons.add),
        label: const Text('Add vehicle'),
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const InkHeader(title: 'Vehicles'),
        Expanded(
          child: switch (vehicles) {
        AsyncData(:final value) when value.isEmpty => Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Text(
                'No vehicles yet. Add your car to publish rides.',
                style: t.bodyMedium?.copyWith(color: AppColors.muted),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        AsyncData(:final value) => ListView.separated(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 96),
            itemCount: value.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (_, i) => _VehicleCard(vehicle: value[i]),
          ),
        AsyncError(:final error) => Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('$error', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: () => ref.invalidate(vehiclesProvider), child: const Text('Try again')),
            ]),
          ),
        _ => const Center(child: CircularProgressIndicator()),
      },
        ),
      ]),
    );
  }
}

class _VehicleCard extends ConsumerWidget {
  const _VehicleCard({required this.vehicle});
  final Vehicle vehicle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = vehicle;
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
        title: Text('${v.make} ${v.model} · ${v.color}'),
        subtitle: Text('${v.plate} · ${v.passengerSeats} passenger ${v.passengerSeats == 1 ? 'seat' : 'seats'}'),
        onTap: () => context.go('$vehiclesPath/${v.id}'),
        trailing: IconButton(
          tooltip: 'Delete ${v.make} ${v.model}',
          icon: const Icon(Icons.delete_outline),
          onPressed: () => _delete(context, ref),
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final ok = await confirm(
      context,
      title: 'Delete vehicle?',
      body: '${vehicle.make} ${vehicle.model} (${vehicle.plate}) will be removed. Rides already published keep it.',
      action: 'Delete',
    );
    if (!ok) return;
    try {
      await ref.read(vehiclesProvider.notifier).remove(vehicle.id);
    } on ApiException catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }
}
