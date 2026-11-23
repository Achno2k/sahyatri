import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/places/place.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/fields.dart';
import '../../../core/widgets/ink_header.dart';
import '../../../core/widgets/place_field.dart';
import '../../rides/data/rides_repo.dart';
import '../../search/application/booking_api.dart' show approvalCutoff, bookingOpen;
import '../../search/presentation/seat_stepper.dart';
import '../../vehicles/data/vehicles_repository.dart';
import '../data/publish_repo.dart';
import 'publish_widgets.dart';
import 'ride_live_page.dart';

/// Publish flow steps, in order (Publish prototype, without stopovers, rules and return ride).
enum PublishStep { pickup, drop, route, date, time, seats, price, booking, review }

const _labels = ['Pickup', 'Drop', 'Route', 'Date', 'Time', 'Seats', 'Price', 'Booking', 'Review'];

/// Which step shows (and fixes) an error on this field.
const _fieldStep = {
  'origin': PublishStep.pickup,
  'pickup': PublishStep.pickup,
  'pickup_note': PublishStep.pickup,
  'destination': PublishStep.drop,
  'drop': PublishStep.drop,
  'drop_note': PublishStep.drop,
  'route_id': PublishStep.route,
  'depart_at': PublishStep.time,
  'vehicle_id': PublishStep.seats,
  'seats_total': PublishStep.seats,
  'price_paise': PublishStep.price,
  'booking_mode': PublishStep.booking,
  'note': PublishStep.review,
};

/// The step for a field error; "pickup.note" style keys belong to their parent field.
PublishStep? _stepOf(String field) => _fieldStep[field] ?? _fieldStep[field.split('.').first];

/// Server field errors keyed by the fields the steps show: "pickup.note" is the pickup note,
/// other nested keys ("pickup.address") show on their parent field with the part named.
Map<String, String> _onScreen(Map<String, String> fields) {
  final out = <String, String>{};
  for (final MapEntry(:key, :value) in fields.entries) {
    final [head, ...rest] = key.split('.');
    final (k, v) = switch (rest) {
      ['note'] when head == 'pickup' || head == 'drop' => ('${head}_note', value),
      [_, ...] when _fieldStep.containsKey(head) => (head, '${rest.join('.')}: $value'),
      _ => (key, value),
    };
    out[k] = out[k] == null ? v : '${out[k]}\n$v';
  }
  return out;
}

/// Now, for the default departure and time checks. Tests move it.
@visibleForTesting
DateTime Function() publishNow = DateTime.now;

class PublishScreen extends ConsumerStatefulWidget {
  const PublishScreen({super.key});

  @override
  ConsumerState<PublishScreen> createState() => _PublishScreenState();
}

class _PublishScreenState extends ConsumerState<PublishScreen> {
  var _step = PublishStep.pickup;
  Place? _from;
  Place? _to;
  NearbySpot? _pickup;
  NearbySpot? _drop;
  int _routeIdx = 0;
  RouteOption? _route;
  late DateTime _date = _defaultDay();
  int? _mins;
  String? _vehicleId;
  int _seats = 1;
  String _mode = 'approval';
  final _pickupNote = TextEditingController();
  final _dropNote = TextEditingController();
  final _price = TextEditingController();
  final _note = TextEditingController();
  final _scroll = ScrollController();
  Map<String, String> _errors = const {};
  String? _error;
  bool _saving = false;
  (RideSummary, RideDraft)? _published;

  @override
  void initState() {
    super.initState();
    // Editing a note drops its stale error.
    for (final (c, f) in [(_pickupNote, 'pickup_note'), (_dropNote, 'drop_note'), (_note, 'note')]) {
      c.addListener(() {
        if (_errors.containsKey(f)) _edit([f], () {});
      });
    }
  }

  @override
  void dispose() {
    for (final c in [_pickupNote, _dropNote, _price, _note]) {
      c.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  /// Earliest departure that an approval ride published now can still take requests for (IOS-04).
  static DateTime _earliest() => publishNow().add(approvalCutoff + const Duration(hours: 1));

  static DateTime _defaultDay() {
    final e = _earliest();
    return DateTime(e.year, e.month, e.day);
  }

  /// 07:00, or the first quarter hour after [_earliest] when that is later on the chosen day.
  int get _time {
    if (_mins != null) return _mins!;
    final e = _earliest();
    if (DateUtils.isSameDay(e, _date)) return ((e.hour * 60 + e.minute + 14) ~/ 15 * 15).clamp(7 * 60, 23 * 60 + 45);
    return 7 * 60;
  }

  DateTime get _departAt => DateTime(_date.year, _date.month, _date.day, _time ~/ 60, _time % 60);

  /// Applies a change and drops the stale errors of [fields].
  void _edit(List<String> fields, VoidCallback change) => setState(() {
        change();
        if (fields.any(_errors.containsKey)) _errors = {..._errors}..removeWhere((k, _) => fields.contains(k));
      });

  Map<String, String> _validate(PublishStep s, List<Vehicle> vehicles) => switch (s) {
        PublishStep.pickup => {
            if (_from == null) 'origin': 'Choose where you leave from' else if (_pickup == null) 'pickup': 'Choose a pickup point',
          },
        PublishStep.drop => {
            if (_to == null)
              'destination': 'Choose where you are going'
            else if (_from != null && _from!.name == _to!.name)
              'destination': 'Pick a different city from where you leave'
            else if (_drop == null)
              'drop': 'Choose a drop point',
          },
        PublishStep.route => {if (_route == null) 'route_id': 'Choose a route'},
        PublishStep.date => const {},
        PublishStep.time => {if (!_departAt.isAfter(publishNow())) 'depart_at': 'Pick a time in the future'},
        PublishStep.seats => () {
            final v = vehicles.where((v) => v.id == _vehicleId).firstOrNull;
            return {
              if (v == null) 'vehicle_id': 'Choose a vehicle',
              if (v != null && _seats > v.passengerSeats) 'seats_total': 'Your vehicle has ${v.passengerSeats} passenger seats',
            };
          }(),
        PublishStep.price => {if (int.tryParse(_price.text) == null) 'price_paise': 'Enter a price per seat'},
        PublishStep.booking => {
            if (!bookingOpen(_mode, _departAt))
              'booking_mode': 'Requests close 5 hours before departure. Pick a later time, or choose Instant booking.',
          },
        PublishStep.review => const {},
      };

  void _go(PublishStep s) {
    FocusScope.of(context).unfocus();
    setState(() {
      _step = s;
      _error = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _back() => _go(PublishStep.values[_step.index - 1]);

  void _next(List<Vehicle> vehicles) {
    if (_step == PublishStep.route) _route = ref.read(routeOptionsProvider((_pickup!, _drop!))).valueOrNull?.elementAtOrNull(_routeIdx);
    // Accepting the time step fixes the shown default: it no longer follows the clock.
    if (_step == PublishStep.time) _mins ??= _time;
    final errs = _validate(_step, vehicles);
    setState(() => _errors = {..._errors, ...errs});
    if (errs.isEmpty) _go(PublishStep.values[_step.index + 1]);
  }

  Future<void> _publish(List<Vehicle> vehicles) async {
    // Re-check every step (time may have passed); stop at the first one with a problem.
    for (final s in PublishStep.values) {
      final errs = _validate(s, vehicles);
      if (errs.isNotEmpty) {
        setState(() => _errors = errs);
        _go(s);
        return;
      }
    }
    final draft = RideDraft(
      vehicleId: _vehicleId!,
      origin: _from!,
      destination: _to!,
      pickup: _pickup!,
      drop: _drop!,
      route: _route!,
      departAt: _departAt,
      seats: _seats,
      pricePaise: int.parse(_price.text) * 100,
      mode: _mode,
      pickupNote: _pickupNote.text,
      dropNote: _dropNote.text,
      note: _note.text,
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final ride = await ref.read(publishRepoProvider).publish(draft);
      ref.invalidate(myRidesProvider);
      if (mounted) setState(() => _published = (ride, draft));
    } on ApiError catch (e) {
      if (!mounted) return;
      final steps = [for (final k in e.fields.keys) ?_stepOf(k)]..sort((a, b) => a.index.compareTo(b.index));
      setState(() {
        _errors = _onScreen(e.fields);
        if (e.fields.containsKey('route_id')) _route = null; // expired or refused: pick again from a fresh list
        _error = e.code == 'onboarding_required' ? 'Finish your profile before publishing a ride.' : e.message;
      });
      if (steps.isNotEmpty) _go(steps.first);
      if (mounted && steps.isNotEmpty) setState(() => _error = null);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _reset() => setState(() {
        _errors = const {};
        _published = null;
        _step = PublishStep.pickup;
        _from = _to = null;
        _pickup = _drop = null;
        _route = null;
        _routeIdx = 0;
        _date = _defaultDay();
        _mins = null;
        for (final c in [_pickupNote, _dropNote, _price, _note]) {
          c.clear();
        }
        _error = null;
      });

  @override
  Widget build(BuildContext context) {
    final vehicles = ref.watch(vehiclesProvider);
    final published = _published;
    final inFlow = published == null && vehicles.valueOrNull?.isNotEmpty == true;
    return PopScope(
      canPop: !inFlow || _step == PublishStep.pickup,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkHeader(
              title: published != null ? 'Ride published' : 'Publish a ride',
              subtitle: published != null
                  ? null
                  : inFlow
                      ? 'Step ${_step.index + 1} of ${PublishStep.values.length} · ${_labels[_step.index]}'
                      : 'Passengers going your way will find it in search',
            ),
            if (inFlow)
              LinearProgressIndicator(
                value: (_step.index + 1) / PublishStep.values.length,
                minHeight: 4,
                color: AppColors.brand,
                backgroundColor: AppColors.line,
              ),
            Expanded(
              child: published != null
                  ? RideLivePage(ride: published.$1, draft: published.$2, onAnother: _reset)
                  : switch (vehicles) {
                      AsyncData(:final value) when value.isEmpty => _NoVehicle(),
                      AsyncData(:final value) => _flow(value),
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
      ),
    );
  }

  Widget _flow(List<Vehicle> vehicles) {
    // Keep the choice valid when the list changes (e.g. a vehicle was deleted on the Profile tab).
    if (!vehicles.any((v) => v.id == _vehicleId)) _vehicleId = vehicles.length == 1 ? vehicles.first.id : null;
    final maxSeats = vehicles.where((v) => v.id == _vehicleId).firstOrNull?.passengerSeats ?? 6;
    if (_seats > maxSeats) _seats = maxSeats;
    final t = Theme.of(context).textTheme;
    final review = _step == PublishStep.review;
    final unknownErrors = _errors.entries.where((e) => _stepOf(e.key) == null).map((e) => '${e.key}: ${e.value}');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            key: ValueKey(_step),
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
            children: switch (_step) {
              PublishStep.pickup => _pickupStep(),
              PublishStep.drop => _dropStep(),
              PublishStep.route => _routeStep(),
              PublishStep.date => _dateStep(),
              PublishStep.time => _timeStep(),
              PublishStep.seats => _seatsStep(vehicles, maxSeats),
              PublishStep.price => _priceStep(),
              PublishStep.booking => _bookingStep(),
              PublishStep.review => _reviewStep(vehicles),
            },
          ),
        ),
        BottomActionBar(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (review)
                for (final m in [?_error, ...unknownErrors])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(m, style: t.bodyMedium?.copyWith(color: AppColors.danger)),
                  ),
              Row(
                children: [
                  if (_step != PublishStep.pickup) ...[
                    SizedBox(
                      width: 54,
                      height: 54,
                      child: IconButton.outlined(
                        tooltip: 'Back',
                        style: IconButton.styleFrom(side: const BorderSide(color: AppColors.line), foregroundColor: AppColors.ink),
                        onPressed: _saving ? null : _back,
                        icon: const Icon(Icons.arrow_back),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: review
                        ? FilledButton(
                            onPressed: _saving ? null : () => _publish(vehicles),
                            child: Text(_saving ? 'Publishing…' : 'Publish ride'),
                          )
                        : FilledButton(onPressed: () => _next(vehicles), child: Text(_continueLabel())),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _continueLabel() => switch (_step) {
        PublishStep.date => 'Continue · ${rideDate(_date)}',
        PublishStep.price when int.tryParse(_price.text) != null => 'Confirm ${rupees(int.parse(_price.text) * 100)} a seat',
        _ => 'Continue',
      };

  // ---- Steps

  List<Widget> _pickupStep() => [
        const StepTitle('Where will you pick up passengers?'),
        const SizedBox(height: 16),
        PlaceField(
          label: 'Leaving from',
          value: _from,
          onChanged: (p) => _edit(['origin', 'pickup', 'destination'], () {
            if (p == _from) return;
            _from = p;
            _pickup = null;
            _clearRoute();
          }),
        ),
        FieldError(_errors['origin']),
        if (_from != null) ...[
          const SizedBox(height: 16),
          Text('Pick a meeting spot near ${_from!.name}: a safe, well-lit place passengers can find easily.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.muted)),
          const SizedBox(height: 12),
          ..._spots(_from!, _pickup, (s) => _edit(['pickup'], () {
                _pickup = s;
                _clearRoute();
              })),
          FieldError(_errors['pickup']),
          if (_pickup != null) ..._spotNote(_pickupNote, 'pickup_note', 'Near the ATM, gate 1…'),
        ],
      ];

  List<Widget> _dropStep() => [
        const StepTitle('Where will you drop them?'),
        const SizedBox(height: 16),
        PlaceField(
          label: 'Going to',
          value: _to,
          onChanged: (p) => _edit(['destination', 'drop'], () {
            if (p == _to) return;
            _to = p;
            _drop = null;
            _clearRoute();
          }),
        ),
        FieldError(_errors['destination']),
        if (_to != null) ...[
          const SizedBox(height: 16),
          Text('Spots near autos and buses make the last mile easy for passengers.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.muted)),
          const SizedBox(height: 12),
          ..._spots(_to!, _drop, (s) => _edit(['drop'], () {
                _drop = s;
                _clearRoute();
              })),
          FieldError(_errors['drop']),
          if (_drop != null) ..._spotNote(_dropNote, 'drop_note', 'Drop by the auto stand…'),
        ],
      ];

  List<Widget> _spots(Place near, NearbySpot? selected, ValueChanged<NearbySpot> onPick) {
    final spots = ref.watch(nearbySpotsProvider(near));
    return switch (spots) {
      AsyncData(:final value) when value.isEmpty => [LoadState.message('No meeting spots found near ${near.name}. Try a nearby city.')],
      AsyncData(:final value) => [
          for (final s in value) ...[
            ChoiceTile(
              title: s.name,
              subtitle: [if (s.address.isNotEmpty) s.address, distanceText(s.distanceM)].join(' · '),
              // Spots are fresh objects on every fetch: compare by id.
              selected: s.id == selected?.id,
              onTap: () => onPick(s),
            ),
            const SizedBox(height: 10),
          ],
        ],
      AsyncError(:final error) => [
          LoadState.message(error is ApiException ? error.message : 'Could not load meeting spots.',
              onRetry: () => ref.invalidate(nearbySpotsProvider(near))),
        ],
      _ => [const LoadState.loading()],
    };
  }

  List<Widget> _spotNote(TextEditingController c, String field, String hint) => [
        const SizedBox(height: 8),
        const FieldLabel('Note for passengers at this spot (optional)'),
        const SizedBox(height: 8),
        PanelField(key: Key(field), controller: c, hint: hint, maxLength: 300, minLines: 1, maxLines: 3),
        FieldError(_errors[field]),
      ];

  /// A pickup or drop change: routes between the old points no longer apply.
  void _clearRoute() {
    _route = null;
    _routeIdx = 0;
  }

  void _pickRoute(List<RouteOption> list, int i) => _edit(['route_id'], () {
        _routeIdx = i;
        _route = list[i];
      });

  List<Widget> _routeStep() {
    final routes = ref.watch(routeOptionsProvider((_pickup!, _drop!)));
    final list = routes.valueOrNull ?? const <RouteOption>[];
    // Coming back here fetches fresh ids: keep the owner's alternative by what it is, not by its id.
    if (routes.hasValue) {
      final same = _route == null ? -1 : list.indexWhere((r) => r.via == _route!.via && r.polyline == _route!.polyline);
      _routeIdx = same >= 0 ? same : (_routeIdx < list.length ? _routeIdx : 0);
    }
    return [
      RouteMapSlot(
        routes: list,
        selected: _routeIdx,
        pickup: _pickup!,
        drop: _drop!,
        onSelect: (i) => _pickRoute(list, i),
      ),
      const SizedBox(height: 16),
      const StepTitle('Which route will you take?'),
      const SizedBox(height: 14),
      ...switch (routes) {
        AsyncData(:final value) when value.isEmpty => [const LoadState.message('No route found between these spots. Try other spots.')],
        AsyncData(:final value) => [
            for (final (i, r) in value.indexed) ...[
              ChoiceTile(
                title: routeTitle(r),
                subtitle: routeSubtitle(r),
                selected: i == _routeIdx,
                onTap: () => _pickRoute(value, i),
              ),
              const SizedBox(height: 10),
            ],
          ],
        AsyncError(:final error) => [
            LoadState.message(error is ApiException ? error.message : 'Could not load routes.',
                onRetry: () => ref.invalidate(routeOptionsProvider((_pickup!, _drop!)))),
          ],
        _ => [const LoadState.loading()],
      },
      FieldError(_errors['route_id']),
      const SizedBox(height: 6),
      Text('Passengers see this route on the live map.', style: Theme.of(context).textTheme.bodySmall),
    ];
  }

  List<Widget> _dateStep() {
    final today = DateUtils.dateOnly(publishNow());
    return [
      const StepTitle('When are you going?', body: 'Pick the day you are driving. Tap another day to change it.'),
      const SizedBox(height: 12),
      Card(
        child: CalendarDatePicker(
          initialDate: _date,
          firstDate: today,
          lastDate: today.add(const Duration(days: 90)),
          onDateChanged: (d) => _edit(['depart_at'], () => _date = d),
        ),
      ),
    ];
  }

  List<Widget> _timeStep() {
    final t = Theme.of(context).textTheme;
    final round = IconButton.styleFrom(side: const BorderSide(color: AppColors.line), foregroundColor: AppColors.ink);
    // Any minute of the day; only the -/+ buttons step by a quarter hour.
    void set(int m) => _edit(['depart_at', 'booking_mode'], () => _mins = m.clamp(0, 23 * 60 + 59));
    final arrive = _route == null ? null : _departAt.add(Duration(seconds: _route!.durationS));
    return [
      StepTitle('What time will you pick up passengers?', body: rideDate(_date)),
      const SizedBox(height: 20),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton.outlined(tooltip: 'Earlier', style: round, onPressed: _time > 0 ? () => set(_time - 15) : null, icon: const Icon(Icons.remove)),
          const SizedBox(width: 16),
          TextButton(
            key: const Key('time'),
            onPressed: () async {
              final picked = await showTimePicker(context: context, initialTime: TimeOfDay(hour: _time ~/ 60, minute: _time % 60));
              if (picked != null && mounted) set(picked.hour * 60 + picked.minute);
            },
            child: Text(hhmm(_time), style: t.headlineLarge),
          ),
          const SizedBox(width: 16),
          IconButton.outlined(tooltip: 'Later', style: round, onPressed: _time + 15 <= 23 * 60 + 59 ? () => set(_time + 15) : null, icon: const Icon(Icons.add)),
        ],
      ),
      const SizedBox(height: 16),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final m in const [360, 420, 480, 1020, 1080])
            ChoiceChip(label: Text(hhmm(m)), selected: _time == m, onSelected: (_) => set(m)),
        ],
      ),
      const SizedBox(height: 16),
      if (arrive != null) Text('Arrives around ${rideTime(arrive)} by your route.', textAlign: TextAlign.center, style: t.bodySmall),
      FieldError(_errors['depart_at']),
    ];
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
    if (id != null && mounted) _edit(['vehicle_id', 'seats_total'], () => _vehicleId = id);
  }

  List<Widget> _seatsStep(List<Vehicle> vehicles, int maxSeats) {
    final t = Theme.of(context).textTheme;
    final vehicle = vehicles.where((v) => v.id == _vehicleId).firstOrNull;
    return [
      const StepTitle('How many passengers can you take?'),
      const SizedBox(height: 16),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FieldRow(
                label: 'Vehicle',
                value: vehicle == null ? null : '${vehicle.make} ${vehicle.model} · ${vehicle.plate}',
                placeholder: 'Choose a vehicle',
                onTap: vehicles.length > 1 ? () => _pickVehicle(vehicles) : null,
                trailing: vehicles.length > 1 ? const Icon(Icons.expand_more, color: AppColors.muted) : null,
              ),
              FieldError(_errors['vehicle_id']),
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
                  SeatStepper(value: _seats, max: maxSeats, bare: true, onChanged: (v) => _edit(['seats_total'], () => _seats = v)),
                ],
              ),
              FieldError(_errors['seats_total']),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _priceStep() {
    final t = Theme.of(context).textTheme;
    return [
      const StepTitle('Set your price per seat', body: 'Passengers pay this to you directly. The app takes nothing from it.'),
      const SizedBox(height: 16),
      TextField(
        key: const Key('price'),
        controller: _price,
        onChanged: (_) => _edit(['price_paise'], () {}),
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
        style: t.headlineLarge,
        decoration: underlineInput(hint: '0', prefix: '₹ ', prefixStyle: t.headlineLarge),
      ),
      FieldError(_errors['price_paise']),
    ];
  }

  List<Widget> _bookingStep() => [
        const StepTitle('How should passengers book?'),
        const SizedBox(height: 16),
        ChoiceTile(
          title: 'Review every request',
          lines: const ['You see who asks and accept or decline', 'Requests close 5 hours before departure'],
          selected: _mode == 'approval',
          onTap: () => _edit(['booking_mode'], () => _mode = 'approval'),
        ),
        const SizedBox(height: 10),
        ChoiceTile(
          title: 'Instant',
          lines: const ['Passengers get a seat straight away', 'Seats fill faster'],
          selected: _mode == 'instant',
          onTap: () => _edit(['booking_mode'], () => _mode = 'instant'),
        ),
        FieldError(_errors['booking_mode']),
      ];

  List<Widget> _reviewStep(List<Vehicle> vehicles) {
    final t = Theme.of(context).textTheme;
    final vehicle = vehicles.where((v) => v.id == _vehicleId).firstOrNull;
    final price = int.tryParse(_price.text) ?? 0;
    void edit(PublishStep s) => _go(s);
    return [
      const StepTitle('Ready to publish your ride?'),
      const SizedBox(height: 16),
      Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('${_from?.name} → ${_to?.name}', style: t.titleMedium),
              const Divider(height: 20),
              ReviewRow(label: 'Pickup', value: _pickup?.name ?? '', detail: _pickupNote.text.trim(), onTap: () => edit(PublishStep.pickup)),
              ReviewRow(label: 'Drop', value: _drop?.name ?? '', detail: _dropNote.text.trim(), onTap: () => edit(PublishStep.drop)),
              if (_route != null)
                ReviewRow(label: 'Route', value: routeSubtitle(_route!), detail: routeTitle(_route!), onTap: () => edit(PublishStep.route)),
              ReviewRow(label: 'Date', value: '${rideDate(_departAt)} · ${hhmm(_time)}', onTap: () => edit(PublishStep.date)),
              ReviewRow(
                label: 'Seats',
                value: '$_seats ${_seats == 1 ? 'seat' : 'seats'}',
                detail: vehicle == null ? null : '${vehicle.make} ${vehicle.model} · ${vehicle.plate}',
                onTap: () => edit(PublishStep.seats),
              ),
              ReviewRow(label: 'Price', value: '${rupees(price * 100)} a seat', onTap: () => edit(PublishStep.price)),
              ReviewRow(label: 'Booking', value: _mode == 'instant' ? 'Instant' : 'You review requests', onTap: () => edit(PublishStep.booking)),
            ],
          ),
        ),
      ),
      const SizedBox(height: 20),
      const FieldLabel('Note for passengers (optional)'),
      const SizedBox(height: 8),
      PanelField(key: const Key('note'), controller: _note, hint: 'Boot space, breaks on the way…', maxLength: 1000),
      FieldError(_errors['note']),
    ];
  }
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
