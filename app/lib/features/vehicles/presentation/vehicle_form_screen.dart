import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/widgets/ink_header.dart';

import '../../../core/api/api_exception.dart';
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
      if (mounted) context.pop();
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

  Widget _field(String key, String label, TextEditingController c, int max, {bool caps = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: TextField(
          controller: c,
          maxLength: max,
          textCapitalization: caps ? TextCapitalization.characters : TextCapitalization.words,
          decoration: InputDecoration(labelText: label, errorText: _errors[key]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _field('make', 'Make', _make, 40),
        _field('model', 'Model', _model, 40),
        _field('color', 'Colour', _color, 30),
        _field('plate', 'Number plate', _plate, 15, caps: true),
        Text('Passenger seats', style: t.titleSmall),
        const SizedBox(height: 4),
        Text('Not counting the driver', style: t.bodySmall),
        const SizedBox(height: 8),
        SegmentedButton<int>(
          showSelectedIcon: false,
          segments: [for (var i = 1; i <= 6; i++) ButtonSegment(value: i, label: Text('$i'))],
          selected: {_seats},
          onSelectionChanged: (s) => setState(() => _seats = s.first),
        ),
        if (_errors['passenger_seats'] != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_errors['passenger_seats']!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
          ),
        const SizedBox(height: 24),
        FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save')),
      ],
    );
  }
}
