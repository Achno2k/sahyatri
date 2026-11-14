import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/places/place.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/place_field.dart';
import '../../rides/data/rides_repo.dart';
import '../../vehicles/data/vehicles_repository.dart';

class PublishScreen extends ConsumerStatefulWidget {
  const PublishScreen({super.key});

  @override
  ConsumerState<PublishScreen> createState() => _PublishScreenState();
}

class _PublishScreenState extends ConsumerState<PublishScreen> {
  Place? _from;
  Place? _to;
  DateTime? _departAt;
  String? _vehicleId;
  int _seats = 1;
  String _mode = 'approval';
  final _price = TextEditingController();
  final _note = TextEditingController();
  Map<String, String> _errors = const {};
  String? _error;
  bool _saving = false;
  RideSummary? _published;

  @override
  void dispose() {
    _price.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickWhen() async {
    final now = DateTime.now();
    final start = _departAt ?? now.add(const Duration(hours: 2));
    final date = await showDatePicker(
      context: context,
      initialDate: start,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 90)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(start));
    if (time == null || !mounted) return;
    _edit('depart_at', () => _departAt = DateTime(date.year, date.month, date.day, time.hour, time.minute));
  }

  /// Applies a field change and drops that field's stale error.
  void _edit(String field, VoidCallback change) => setState(() {
        change();
        if (_errors.containsKey(field)) _errors = {..._errors}..remove(field);
      });

  Map<String, String> _validate(int? maxSeats) => {
        if (_from == null) 'origin': 'Choose where you leave from',
        if (_to == null)
          'destination': 'Choose where you are going'
        else if (_from != null && _from!.name == _to!.name)
          'destination': 'Pick a different city from where you leave',
        if (_departAt == null)
          'depart_at': 'Choose a date and time'
        else if (!_departAt!.isAfter(DateTime.now()))
          'depart_at': 'Pick a time in the future',
        if (_vehicleId == null) 'vehicle_id': 'Choose a vehicle',
        if (int.tryParse(_price.text) == null) 'price_paise': 'Enter a price per seat',
        if (maxSeats != null && _seats > maxSeats) 'seats_total': 'Your vehicle has $maxSeats passenger seats',
      };

  Future<void> _publish(List<Vehicle> vehicles) async {
    final vehicle = vehicles.where((v) => v.id == _vehicleId).firstOrNull;
    final local = _validate(vehicle?.passengerSeats);
    setState(() {
      _errors = local;
      _error = null;
    });
    if (local.isNotEmpty) return;
    setState(() => _saving = true);
    try {
      final body = await ref.read(apiClientProvider).post('/rides', data: {
        'vehicle_id': _vehicleId,
        'origin': _from!.toJson(),
        'destination': _to!.toJson(),
        'depart_at': _departAt!.toUtc().toIso8601String(),
        'seats_total': _seats,
        'price_paise': int.parse(_price.text) * 100,
        'booking_mode': _mode,
        'note': _note.text.trim().isEmpty ? null : _note.text.trim(),
      });
      final ride = RideSummary.fromJson(body as Map<String, dynamic>);
      ref.invalidate(myRidesProvider);
      if (mounted) setState(() => _published = ride);
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        _errors = e.fields;
        _error = e.code == 'onboarding_required' ? 'Finish your profile before publishing a ride.' : e.message;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _reset() => setState(() {
        _published = null;
        _from = _to = _departAt = null;
        _price.clear();
        _note.clear();
        _errors = const {};
      });

  @override
  Widget build(BuildContext context) {
    final vehicles = ref.watch(vehiclesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Publish a ride')),
      body: _published != null
          ? _Published(ride: _published!, onAnother: _reset)
          : switch (vehicles) {
              AsyncData(:final value) when value.isEmpty => _NoVehicle(),
              AsyncData(:final value) => _form(value),
              AsyncError(:final error) => Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('$error', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: () => ref.invalidate(vehiclesProvider), child: const Text('Try again')),
                  ]),
                ),
              _ => const Center(child: CircularProgressIndicator()),
            },
    );
  }

  Widget _form(List<Vehicle> vehicles) {
    final t = Theme.of(context).textTheme;
    // Keep the choice valid when the list changes (e.g. a vehicle was deleted on the Profile tab).
    if (!vehicles.any((v) => v.id == _vehicleId)) _vehicleId = vehicles.length == 1 ? vehicles.first.id : null;
    final maxSeats = vehicles.where((v) => v.id == _vehicleId).firstOrNull?.passengerSeats ?? 6;
    if (_seats > maxSeats) _seats = maxSeats;
    const gap = SizedBox(height: 14);
    final unknownErrors = _errors.entries
        .where((e) => !const {'origin', 'destination', 'depart_at', 'vehicle_id', 'price_paise', 'seats_total', 'note'}.contains(e.key))
        .map((e) => '${e.key}: ${e.value}');
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        PlaceField(label: 'Leaving from', value: _from, onChanged: (p) => _edit('origin', () => _from = p)),
        _ErrorText(_errors['origin']),
        gap,
        PlaceField(label: 'Going to', value: _to, onChanged: (p) => _edit('destination', () => _to = p)),
        _ErrorText(_errors['destination']),
        gap,
        InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: _pickWhen,
          child: InputDecorator(
            decoration: InputDecoration(labelText: 'Date and time', errorText: _errors['depart_at']),
            isEmpty: _departAt == null,
            child: Text(_departAt == null ? '' : rideDateTime(_departAt!), style: t.titleMedium),
          ),
        ),
        gap,
        DropdownButtonFormField<String>(
          initialValue: _vehicleId,
          decoration: InputDecoration(labelText: 'Vehicle', errorText: _errors['vehicle_id']),
          items: [
            for (final v in vehicles) DropdownMenuItem(value: v.id, child: Text('${v.make} ${v.model} · ${v.plate}')),
          ],
          onChanged: (id) => _edit('vehicle_id', () => _vehicleId = id),
        ),
        gap,
        Text('Seats to offer', style: t.titleSmall),
        const SizedBox(height: 8),
        SegmentedButton<int>(
          showSelectedIcon: false,
          segments: [for (var i = 1; i <= maxSeats; i++) ButtonSegment(value: i, label: Text('$i'))],
          selected: {_seats},
          onSelectionChanged: (s) => setState(() => _seats = s.first),
        ),
        _ErrorText(_errors['seats_total']),
        gap,
        TextField(
          controller: _price,
          onChanged: (_) => _edit('price_paise', () {}),
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
          decoration: InputDecoration(
            labelText: 'Price per seat',
            prefixText: '₹ ',
            helperText: 'Passengers pay this to you after the ride',
            errorText: _errors['price_paise'],
          ),
        ),
        gap,
        Text('Booking', style: t.titleSmall),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'approval', label: Text('I approve requests')),
            ButtonSegment(value: 'instant', label: Text('Instant')),
          ],
          selected: {_mode},
          onSelectionChanged: (s) => setState(() => _mode = s.first),
        ),
        gap,
        TextField(
          controller: _note,
          maxLength: 1000,
          minLines: 2,
          maxLines: 5,
          decoration: InputDecoration(labelText: 'Note for passengers (optional)', errorText: _errors['note'], alignLabelWithHint: true),
        ),
        for (final m in [?_error, ...unknownErrors]) _ErrorText(m),
        const SizedBox(height: 16),
        FilledButton(onPressed: _saving ? null : () => _publish(vehicles), child: Text(_saving ? 'Publishing…' : 'Publish ride')),
      ],
    );
  }
}

class _ErrorText extends StatelessWidget {
  const _ErrorText(this.text);
  final String? text;

  @override
  Widget build(BuildContext context) => text == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 6, left: 12),
          child: Text(text!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.danger)),
        );
}

class _NoVehicle extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Add your vehicle first', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text('Passengers see the car they will travel in.', textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: () => context.go('${Routes.profile}/vehicles/add'), child: const Text('Add vehicle')),
          ]),
        ),
      );
}

class _Published extends StatelessWidget {
  const _Published({required this.ride, required this.onAnother});
  final RideSummary ride;
  final VoidCallback onAnother;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Icon(Icons.check_circle, color: AppColors.success, size: 56),
        const SizedBox(height: 12),
        Text('Ride published', style: t.headlineMedium, textAlign: TextAlign.center),
        const SizedBox(height: 8),
        Text('${ride.from} → ${ride.to}', style: t.titleMedium, textAlign: TextAlign.center),
        Text(rideDateTime(ride.departAt), textAlign: TextAlign.center),
        const SizedBox(height: 8),
        Text(
          '${ride.seatsTotal} seats at ${rupees(ride.pricePaise)} each. Passengers pay a ${rupees(ride.feePaise)} booking fee per seat in the app.',
          style: t.bodyMedium?.copyWith(color: AppColors.muted),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: () => context.go(Routes.myRide(ride.id)), child: const Text('View ride')),
        const SizedBox(height: 10),
        OutlinedButton(onPressed: onAnother, child: const Text('Publish another')),
      ],
    );
  }
}
