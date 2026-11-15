import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_exception.dart';
import '../places/place.dart';
import '../places/places_repo.dart';
import '../theme.dart';

/// Tappable field that opens a search sheet over GET /places/autocomplete.
class PlaceField extends StatelessWidget {
  const PlaceField({super.key, required this.label, required this.value, required this.onChanged, this.bare = false});

  final String label;

  /// No box, for fields that sit inside a card.
  final bool bare;
  final Place? value;
  final ValueChanged<Place> onChanged;

  Future<void> _open(BuildContext context) async {
    final p = await showModalBottomSheet<Place>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _PlaceSearchSheet(title: label),
    );
    if (p != null) onChanged(p);
  }

  @override
  Widget build(BuildContext context) {
    if (bare) return FieldRow(label: label, value: value?.name, placeholder: 'Choose a city', onTap: () => _open(context));
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => _open(context),
      child: InputDecorator(
        decoration: InputDecoration(labelText: label),
        isEmpty: value == null,
        child: Text(value?.name ?? '', style: Theme.of(context).textTheme.titleMedium),
      ),
    );
  }
}

/// Uppercase muted label over a value, no box: the in-card field style of Search and Publish.
class FieldRow extends StatelessWidget {
  const FieldRow({super.key, required this.label, required this.value, this.placeholder = '', this.onTap, this.trailing});

  final String label;
  final String? value;
  final String placeholder;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label.toUpperCase(), style: t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted)),
                  const SizedBox(height: 4),
                  Text(
                    value ?? placeholder,
                    style: value == null ? t.titleMedium?.copyWith(color: AppColors.muted, fontWeight: FontWeight.w400) : t.titleMedium,
                  ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

class _PlaceSearchSheet extends ConsumerStatefulWidget {
  const _PlaceSearchSheet({required this.title});
  final String title;

  @override
  ConsumerState<_PlaceSearchSheet> createState() => _PlaceSearchSheetState();
}

class _PlaceSearchSheetState extends ConsumerState<_PlaceSearchSheet> {
  Timer? _debounce;
  List<Place> _results = const [];
  String? _error;
  bool _loading = false;
  int _seq = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _search(q.trim()));
  }

  Future<void> _search(String q) async {
    final seq = ++_seq;
    if (q.length < 2) {
      setState(() {
        _results = const [];
        _error = null;
        _loading = false;
      });
      return;
    }
    setState(() => _loading = true);
    try {
      final r = await ref.read(placesRepoProvider).autocomplete(q);
      if (mounted && seq == _seq) {
        setState(() {
          _results = r;
          _error = null;
          _loading = false;
        });
      }
    } on ApiException catch (e) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.75,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 8, 0),
              child: Row(children: [
                Expanded(child: Text(widget.title, style: Theme.of(context).textTheme.titleMedium)),
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: TextField(
                autofocus: true,
                decoration: const InputDecoration(hintText: 'City or place', prefixIcon: Icon(Icons.search)),
                onChanged: _onChanged,
              ),
            ),
            if (_loading) const LinearProgressIndicator(minHeight: 2),
            if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.danger))),
            Expanded(
              child: ListView.separated(
                itemCount: _results.length,
                separatorBuilder: (_, _) => const Divider(),
                itemBuilder: (_, i) => ListTile(
                  leading: const Icon(Icons.place_outlined, color: AppColors.muted),
                  title: Text(_results[i].name),
                  subtitle: Text(_results[i].description),
                  onTap: () => Navigator.of(context).pop(_results[i]),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
