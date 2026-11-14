import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/places/place.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/place_field.dart';
import '../application/booking_api.dart';
import 'ride_card.dart';
import 'seat_stepper.dart';

/// Search tab: from, to, date, seats -> GET /search/rides, results below the form.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  Place? _from;
  Place? _to;
  DateTime _date = DateUtils.dateOnly(DateTime.now());
  int _seats = 1;

  List<Json>? _results; // null until the first search
  Map<String, Object>? _query; // filters the shown results belong to; "more" pages reuse them
  String? _next;
  String? _error;
  bool _loading = false;
  int _seq = 0; // bumped on every search and filter edit; older responses are dropped

  /// A filter edit makes the shown results stale: clear them and ignore any response in flight.
  void _edit(VoidCallback change) => setState(() {
        change();
        _seq++;
        _results = null;
        _query = null;
        _next = null;
        _error = null;
        _loading = false;
      });

  Future<void> _search({bool more = false}) async {
    if (!more) {
      if (_from == null || _to == null) {
        setState(() => _error = 'Choose where you are leaving from and going to');
        return;
      }
      _query = {
        'from_lat': _from!.lat,
        'from_lng': _from!.lng,
        'to_lat': _to!.lat,
        'to_lng': _to!.lng,
        'date': DateFormat('yyyy-MM-dd').format(_date), // the India date: device time on Indian phones
        'seats': _seats,
      };
    }
    final query = {..._query!, if (more) 'cursor': _next!};
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
      if (!more) _results = null;
    });
    try {
      final page = (await ref.read(apiClientProvider).get('/search/rides', query: query)) as Json;
      if (!mounted || seq != _seq) return;
      setState(() {
        _results = [...?(more ? _results : null), ...(page['items'] as List).cast<Json>()];
        _next = page['next_cursor'] as String?;
      });
    } on ApiException catch (e) {
      if (mounted && seq == _seq) setState(() => _error = bookingErrorText(e));
    } finally {
      if (mounted && seq == _seq) setState(() => _loading = false);
    }
  }

  Future<void> _pickDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final d = await showDatePicker(
      context: context,
      initialDate: _date.isBefore(today) ? today : _date,
      firstDate: today,
      lastDate: today.add(const Duration(days: 90)),
    );
    if (d != null) _edit(() => _date = d);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final results = _results;
    return Scaffold(
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
        child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: AppColors.ink,
            padding: EdgeInsets.fromLTRB(20, MediaQuery.paddingOf(context).top + 20, 20, 64),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('FIND A RIDE', style: t.labelSmall?.copyWith(letterSpacing: 2, color: AppColors.accentSoft)),
                const SizedBox(height: 6),
                Text('Where are you headed?', style: t.headlineMedium?.copyWith(color: AppColors.paper)),
              ],
            ),
          ),
          Transform.translate(
            offset: const Offset(0, -44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const _RouteMarkers(),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              children: [
                                PlaceField(label: 'Leaving from', value: _from, bare: true, onChanged: (p) => _edit(() => _from = p)),
                                const Divider(),
                                PlaceField(label: 'Going to', value: _to, bare: true, onChanged: (p) => _edit(() => _to = p)),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const Divider(),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: _pickDate,
                              child: InputDecorator(
                                decoration: const InputDecoration(
                                  labelText: 'Date',
                                  filled: false,
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  prefixIcon: Icon(Icons.calendar_today_outlined, size: 18, color: AppColors.muted),
                                ),
                                child: Text(rideDate(_date), style: t.titleMedium),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SeatStepper(value: _seats, max: 6, onChanged: (v) => _edit(() => _seats = v)),
                        ],
                      ),
                      const SizedBox(height: 16),
                      FilledButton(onPressed: _loading ? null : _search, child: const Text('Find rides')),
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(_error!, style: t.bodyMedium?.copyWith(color: AppColors.danger)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (results != null && results.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(
                '${results.length}${_next != null ? '+' : ''} ${results.length == 1 ? 'RIDE' : 'RIDES'} · ${rideDate(_date).toUpperCase()}',
                style: t.labelSmall?.copyWith(letterSpacing: 1.2, color: AppColors.muted),
              ),
            ),
          if (results != null && results.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
              child: Text('No rides on this route that day. Try another date.',
                  style: t.bodyMedium?.copyWith(color: AppColors.muted), textAlign: TextAlign.center),
            ),
          for (final ride in results ?? const <Json>[])
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: RideCard(
                ride: ride,
                onTap: () => context.push('${Routes.search}/ride/${ride['id']}?seats=${_query!['seats']}'),
              ),
            ),
          if (_loading) const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator())),
          if (!_loading && _next != null && results != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: OutlinedButton(onPressed: () => _search(more: true), child: const Text('Show more rides')),
            ),
        ],
      ),
      ),
      ),
    );
  }
}

/// Origin dot, connecting line and destination square, as on the Find prototype.
class _RouteMarkers extends StatelessWidget {
  const _RouteMarkers();

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: AppColors.ink, width: 2)),
        ),
        Container(width: 2, height: 52, color: AppColors.line),
        Container(width: 11, height: 11, decoration: BoxDecoration(color: AppColors.brand, borderRadius: BorderRadius.circular(2))),
      ],
    );
  }
}
