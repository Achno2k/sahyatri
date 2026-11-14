import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/routes.dart';
import '../../../core/widgets/fields.dart';
import '../../../core/widgets/ink_header.dart';
import '../../search/presentation/seat_stepper.dart';
import '../data/vehicles_repository.dart';

/// Add a vehicle ([id] null) or edit one.
class VehicleFormScreen extends ConsumerWidget {
  const VehicleFormScreen({super.key, this.id});
  final String? id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(vehiclesProvider);
    Widget page(Widget body) => Scaffold(
          body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            InkHeader(title: id == null ? 'Add vehicle' : 'Edit vehicle'),
            Expanded(child: body),
          ]),
        );
    if (id == null) return page(const _Form(vehicle: null));
    final vehicle = list.valueOrNull?.where((v) => v.id == id).firstOrNull;
    return page(vehicle != null
        ? _Form(vehicle: vehicle)
        : Center(child: list.isLoading ? const CircularProgressIndicator() : const Text('Vehicle not found')));
  }
}

class _Form extends ConsumerStatefulWidget {
  const _Form({required this.vehicle});
  final Vehicle? vehicle;

  @override
  ConsumerState<_Form> createState() => _FormState();
}

class _FormState extends ConsumerState<_Form> {
  late final _make = TextEditingController(text: widget.vehicle?.make);
  late final _model = TextEditingController(text: widget.vehicle?.model);
  late final _color = TextEditingController(text: widget.vehicle?.color);
  late final _plate = TextEditingController(text: widget.vehicle?.plate);
  late int _seats = widget.vehicle?.passengerSeats ?? 4;
  Map<String, String> _errors = const {};
  bool _saving = false;

  @override
  void dispose() {
    _make.dispose();
    _model.dispose();
    _color.dispose();
    _plate.dispose();
    super.dispose();
  }

  Map<String, String> _validate(Map<String, Object> f) => {
        for (final k in ['make', 'model', 'color', 'plate'])
          if ((f[k] as String).isEmpty) k: 'Required',
        if ((f['plate'] as String).isNotEmpty && (f['plate'] as String).length < 4) 'plate': 'Too short',
      };

  Future<void> _save() async {
    final fields = <String, Object>{
      'make': _make.text.trim(),
      'model': _model.text.trim(),
      'color': _color.text.trim(),
      'plate': _plate.text.trim(),
      'passenger_seats': _seats,
    };
    final local = _validate(fields);
    if (local.isNotEmpty) return setState(() => _errors = local);
    setState(() {
      _saving = true;
      _errors = const {};
    });
    final ctrl = ref.read(vehiclesProvider.notifier);
    try {
      final v = widget.vehicle;
      await (v == null ? ctrl.add(fields) : ctrl.edit(v.id, fields));
      if (!mounted) return;
      // Came from Publish's "Add vehicle": go back there with the new car (QA-07).
      GoRouterState.of(context).uri.queryParameters['then'] == 'publish' ? context.go(Routes.publish) : context.pop();
    } on ApiError catch (e) {
      if (!mounted) return; // user left while the request was in flight
      if (e.fields.isNotEmpty) {
        setState(() => _errors = e.fields);
      } else {
        _snack(e.message);
      }
    } on ApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Widget _field(String key, String label, TextEditingController c, int max, {String? hint, bool caps = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FieldLabel(label),
          TextField(
            key: Key(label),
            controller: c,
            maxLength: max,
            buildCounter: counterNearLimit(5),
            textCapitalization: caps ? TextCapitalization.characters : TextCapitalization.words,
            style: Theme.of(context).textTheme.titleMedium,
            decoration: underlineInput(hint: hint, error: _errors[key]),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  _field('make', 'Make', _make, 40, hint: 'e.g. Maruti'),
                  _field('model', 'Model', _model, 40, hint: 'e.g. Swift'),
                  _field('color', 'Colour', _color, 30, hint: 'e.g. White'),
                  _field('plate', 'Number plate', _plate, 15, hint: 'e.g. MH 12 AB 1234', caps: true),
                ]),
              ),
            ),
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Passenger seats', style: t.titleSmall),
                      Text('Not counting the driver', style: t.bodySmall),
                    ]),
                  ),
                  SeatStepper(value: _seats, max: 6, bare: true, onChanged: (v) => setState(() => _seats = v)),
                ]),
              ),
            ),
            FieldError(_errors['passenger_seats']),
          ],
        ),
      ),
      BottomActionBar(child: FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save'))),
    ]);
  }
}
