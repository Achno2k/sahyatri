import 'package:flutter/cupertino.dart' show CupertinoDatePickerMode;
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
import '../../../core/widgets/date_sheet.dart';
import '../../../core/widgets/ink_header.dart';
import '../../../core/widgets/place_field.dart';
import '../../search/application/booking_api.dart' show approvalCutoff, bookingOpen;
import '../../search/presentation/ride_card.dart' show RouteMarkers;
import '../../search/presentation/seat_stepper.dart';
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
    // Default past the approval cutoff so a ride published with the defaults can be booked (IOS-04).
    final start = _departAt ?? now.add(approvalCutoff + const Duration(hours: 1));
    final first = DateTime(now.year, now.month, now.day), last = now.add(const Duration(days: 90));
    if (useWheelPicker(context)) {
      final when = await showDateSheet(context,
          title: 'Departure', initial: start, first: first, last: last, mode: CupertinoDatePickerMode.dateAndTime);
      if (when != null && mounted) _edit('depart_at', () => _departAt = when);
      return;
    }
    final date = await showDatePicker(context: context, initialDate: start, firstDate: first, lastDate: last);
    if (date == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(start));
    if (time == null || !mounted) return;
    _edit('depart_at', () => _departAt = DateTime(date.year, date.month, date.day, time.hour, time.minute));
  }

  Future<void> _pickVehicle(List<Vehicle> vehicles) async {
    final id = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          for (final v in vehicles)
            ListTile(
              leading: Icon(v.id == _vehicleId ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: v.id == _vehicleId ? AppColors.brand : AppColors.muted),
              title: Text('${v.make} ${v.model}'),
              subtitle: Text('${v.plate} · ${v.passengerSeats} passenger seats'),
              onTap: () => Navigator.pop(context, v.id),
            ),
        ],
      ),
    );
    if (id != null && mounted) _edit('vehicle_id', () => _vehicleId = id);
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
          'depart_at': 'Pick a time in the future'
        else if (!bookingOpen(_mode, _departAt!))
          'depart_at': 'Requests close 5 hours before departure. Pick a later time, or choose Instant booking.',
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
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkHeader(
            title: _published != null ? 'Ride published' : 'Publish a ride',
            subtitle: _published != null ? null : 'Passengers going your way will find it in search',
          ),
          Expanded(
            child: _published != null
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
          ),
        ],
      ),
    );
  }

  Widget _form(List<Vehicle> vehicles) {
    final t = Theme.of(context).textTheme;
    // Keep the choice valid when the list changes (e.g. a vehicle was deleted on the Profile tab).
    if (!vehicles.any((v) => v.id == _vehicleId)) _vehicleId = vehicles.length == 1 ? vehicles.first.id : null;
    final maxSeats = vehicles.where((v) => v.id == _vehicleId).firstOrNull?.passengerSeats ?? 6;
    if (_seats > maxSeats) _seats = maxSeats;
    final vehicle = vehicles.where((v) => v.id == _vehicleId).firstOrNull;
    const gap = SizedBox(height: 14);
    final label = t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted);
    final unknownErrors = _errors.entries
        .where((e) => !const {'origin', 'destination', 'depart_at', 'vehicle_id', 'price_paise', 'seats_total', 'note'}.contains(e.key))
        .map((e) => '${e.key}: ${e.value}');
    Widget card(String title, List<Widget> children) => Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [Text(title, style: label), const SizedBox(height: 12), ...children],
            ),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const RouteMarkers(gap: 56),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                PlaceField(label: 'Leaving from', value: _from, bare: true, onChanged: (p) => _edit('origin', () => _from = p)),
                                const Divider(),
                                PlaceField(label: 'Going to', value: _to, bare: true, onChanged: (p) => _edit('destination', () => _to = p)),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.outlined(
                            tooltip: 'Swap',
                            style: IconButton.styleFrom(side: const BorderSide(color: AppColors.line), foregroundColor: AppColors.ink),
                            onPressed: _from == null && _to == null
                                ? null
                                : () => _edit('destination', () {
                                      final f = _from;
                                      _from = _to;
                                      _to = f;
                                    }),
                            icon: const Icon(Icons.swap_vert, size: 20),
                          ),
                        ],
                      ),
                      _ErrorText(_errors['origin']),
                      _ErrorText(_errors['destination']),
                      const Divider(height: 24),
                      FieldRow(
                        label: 'Departure',
                        value: _departAt == null ? null : rideDateTime(_departAt!),
                        placeholder: 'Choose date and time',
                        onTap: _pickWhen,
                        trailing: const Icon(Icons.calendar_today_outlined, size: 18, color: AppColors.muted),
                      ),
                      _ErrorText(_errors['depart_at']),
                    ],
                  ),
                ),
              ),
              gap,
              card('CAR AND SEATS', [
                FieldRow(
                  label: 'Vehicle',
                  value: vehicle == null ? null : '${vehicle.make} ${vehicle.model} · ${vehicle.plate}',
                  placeholder: 'Choose a vehicle',
                  onTap: vehicles.length > 1 ? () => _pickVehicle(vehicles) : null,
                  trailing: vehicles.length > 1 ? const Icon(Icons.expand_more, color: AppColors.muted) : null,
                ),
                _ErrorText(_errors['vehicle_id']),
                const Divider(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Seats to offer', style: t.titleSmall),
                          Text('Up to $maxSeats in this car', style: t.bodySmall),
                        ],
                      ),
                    ),
                    SeatStepper(value: _seats, max: maxSeats, bare: true, onChanged: (v) => _edit('seats_total', () => _seats = v)),
                  ],
                ),
                _ErrorText(_errors['seats_total']),
                const Divider(height: 20),
                Text('PRICE PER SEAT', style: label),
                TextField(
                  key: const Key('price'),
                  controller: _price,
                  onChanged: (_) => _edit('price_paise', () {}),
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                  style: t.headlineSmall,
                  decoration: InputDecoration(
                    prefixText: '₹ ',
                    prefixStyle: t.headlineSmall,
                    hintText: '0',
                    filled: false,
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                    border: const UnderlineInputBorder(borderSide: BorderSide(color: AppColors.line)),
                    enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: AppColors.line)),
                    focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: AppColors.ink, width: 1.5)),
                  ),
                ),
                const SizedBox(height: 6),
                Text('Passengers pay this to you after the ride', style: t.bodySmall),
                _ErrorText(_errors['price_paise']),
              ]),
              gap,
              card('BOOKING', [
                _ModeOption(
                  title: 'I approve requests',
                  body: 'You see who asks and accept or decline.',
                  selected: _mode == 'approval',
                  onTap: () => _edit('depart_at', () => _mode = 'approval'),
                ),
                const SizedBox(height: 8),
                _ModeOption(
                  title: 'Instant',
                  body: 'Seats are confirmed as soon as the passenger pays the fee.',
                  selected: _mode == 'instant',
                  onTap: () => _edit('depart_at', () => _mode = 'instant'),
                ),
                const SizedBox(height: 16),
                Text('NOTE FOR PASSENGERS (OPTIONAL)', style: label),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(color: AppColors.paper, borderRadius: BorderRadius.circular(12)),
                  child: TextField(
                    key: const Key('note'),
                    controller: _note,
                    maxLength: 1000,
                    minLines: 2,
                    maxLines: 5,
                    buildCounter: (_, {required currentLength, required isFocused, maxLength}) =>
                        currentLength < 900 ? null : Text('$currentLength/$maxLength'),
                    decoration: const InputDecoration(
                      hintText: 'Luggage space, stops on the way, pickup spot…',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
                _ErrorText(_errors['note']),
              ]),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: const BoxDecoration(color: AppColors.card, border: Border(top: BorderSide(color: AppColors.line))),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final m in [?_error, ...unknownErrors])
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(m, style: t.bodyMedium?.copyWith(color: AppColors.danger)),
                ),
              FilledButton(onPressed: _saving ? null : () => _publish(vehicles), child: Text(_saving ? 'Publishing…' : 'Publish ride')),
            ],
          ),
        ),
      ],
    );
  }
}

/// One booking-mode choice: paper row; peach tint, line border and brand radio when selected.
class _ModeOption extends StatelessWidget {
  const _ModeOption({required this.title, required this.body, required this.selected, required this.onTap});
  final String title;
  final String body;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: selected ? AppColors.accentSoft.withValues(alpha: 0.22) : AppColors.paper,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? AppColors.line : AppColors.paper),
          ),
          child: Row(
            children: [
              Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off, size: 20, color: selected ? AppColors.brand : AppColors.muted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: t.titleSmall),
                    const SizedBox(height: 2),
                    Text(body, style: t.bodySmall),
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
            Container(
              width: 64,
              height: 64,
              decoration: const BoxDecoration(color: AppColors.lineSoft, shape: BoxShape.circle),
              child: const Icon(Icons.directions_car_outlined, color: AppColors.ink, size: 30),
            ),
            const SizedBox(height: 14),
            Text('Add your vehicle first', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text('Passengers see the car they will travel in.', textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: () => context.go('${Routes.profile}/vehicles/add?then=publish'), child: const Text('Add vehicle')),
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
      padding: const EdgeInsets.fromLTRB(16, 28, 16, 24),
      children: [
        Center(
          child: Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(color: AppColors.successSoft, shape: BoxShape.circle),
            child: const Icon(Icons.check, color: AppColors.success, size: 34),
          ),
        ),
        const SizedBox(height: 14),
        Text('Your ride is live', style: t.headlineMedium, textAlign: TextAlign.center),
        const SizedBox(height: 6),
        Text('Passengers can find and book it now.', style: t.bodyMedium?.copyWith(color: AppColors.muted), textAlign: TextAlign.center),
        const SizedBox(height: 24),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${ride.from} → ${ride.to}', style: t.titleMedium),
                const SizedBox(height: 2),
                Text(rideDateTime(ride.departAt), style: t.bodySmall),
                const Divider(height: 24),
                Text(
                  '${ride.seatsTotal} ${ride.seatsTotal == 1 ? 'seat' : 'seats'} at ${rupees(ride.pricePaise)} each, paid to you after the ride. '
                  'Passengers also pay a ${rupees(ride.feePaise)} booking fee per seat in the app.',
                  style: t.bodyMedium?.copyWith(color: AppColors.muted),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: () => context.go(Routes.myRide(ride.id)), child: const Text('View ride')),
        const SizedBox(height: 10),
        OutlinedButton(onPressed: onAnother, child: const Text('Publish another')),
      ],
    );
  }
}
