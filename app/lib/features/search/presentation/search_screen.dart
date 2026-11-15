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
import '../../../core/widgets/date_sheet.dart';
import '../../../core/widgets/place_field.dart';
import '../application/booking_api.dart';
import '../../inbox/application/inbox_providers.dart' show meIdProvider;
import 'ride_card.dart';
import 'seat_stepper.dart';
import '../../auth/presentation/brand_mark.dart';
import '../../profile/data/me_repository.dart';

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
    final initial = _date.isBefore(today) ? today : _date, last = today.add(const Duration(days: 90));
    final picker = useWheelPicker(context)
        ? showDateSheet(context, title: 'Date', initial: initial, first: today, last: last)
        : showDatePicker(context: context, initialDate: initial, firstDate: today, lastDate: last);
    final d = await picker;
    if (d != null) _edit(() => _date = DateUtils.dateOnly(d));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final results = _results;
    final firstName = (ref.watch(meProvider).valueOrNull?.name ?? '').split(' ').first;
    final meId = ref.watch(meIdProvider).valueOrNull;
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
            padding: EdgeInsets.fromLTRB(20, MediaQuery.paddingOf(context).top + 16, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const BrandMark(tagline: false, compact: true),
                const SizedBox(height: 20),
                Text(
                  firstName.isEmpty ? 'Where are you headed?' : 'Where are you headed, $firstName?',
                  style: t.headlineMedium?.copyWith(color: AppColors.paper),
                ),
              ],
            ),
          ),
          Stack(
            children: [
              const Positioned(left: 0, right: 0, top: 0, height: 48, child: ColoredBox(color: AppColors.ink)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 12, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const RouteMarkers(gap: 56),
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
                            const SizedBox(width: 8),
                            IconButton.outlined(
                              tooltip: 'Swap',
                              style: IconButton.styleFrom(side: const BorderSide(color: AppColors.line), foregroundColor: AppColors.ink),
                              onPressed: _from == null && _to == null
                                  ? null
                                  : () => _edit(() {
                                        final f = _from;
                                        _from = _to;
                                        _to = f;
                                      }),
                              icon: const Icon(Icons.swap_vert, size: 20),
                            ),
                          ],
                        ),
                        const Divider(height: 20),
                        Row(
                          children: [
                            Expanded(child: Text('DATE', style: t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted))),
                            Text('SEATS', style: t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted)),
                            const SizedBox(width: 4),
                          ],
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: _pickDate,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(minHeight: 48),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text(rideDate(_date), style: t.titleMedium, semanticsLabel: 'Date, ${rideDate(_date)}'),
                                  ),
                                ),
                              ),
                            ),
                            SeatStepper(value: _seats, max: 6, bare: true, onChanged: (v) => _edit(() => _seats = v)),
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
            ],
          ),
          const SizedBox(height: 24),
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
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.inkBorder.withValues(alpha: 0.35)),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  children: [
                    Text('No rides on this route that day', style: t.titleMedium, textAlign: TextAlign.center),
                    const SizedBox(height: 6),
                    Text('Try another date, or a bigger city nearby.', style: t.bodyMedium?.copyWith(color: AppColors.muted), textAlign: TextAlign.center),
                  ],
                ),
              ),
            ),
          for (final ride in results ?? const <Json>[])
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: RideCard(
                ride: ride,
                showDate: false,
                mine: meId != null && (ride['driver'] as Json)['id'] == meId,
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
