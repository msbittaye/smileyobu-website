import 'i18n/material.dart';
import 'reading_help.dart';
import 'package:latlong2/latlong.dart';

import 'finance_widgets.dart' show gmd;
import 'location_services.dart' show RoutingService;
import 'supabase/dispatch_server.dart';
import 'sy_map.dart';

/// Several drop-offs on the rider's phone: what the server says about the whole trip
/// ('trip' in an offer or delivery; null for a normal delivery).
class RiderTrip {
  RiderTrip(this.json);
  final Map<String, dynamic> json;

  static RiderTrip? of(Map<String, dynamic>? r) {
    final t = DispatchServer.mapOrNull(r?['trip']);
    return t == null || t['trip_id'] == null ? null : RiderTrip(t);
  }

  String get id => '${json['trip_id']}';
  int get stop => (json['stop'] as num?)?.toInt() ?? 1;
  int get count => (json['count'] as num?)?.toInt() ?? 1;
  num get total => (json['total_gmd'] as num?) ?? 0;
  num get legFee => (json['leg_fee_gmd'] as num?) ?? 0;
  bool get finished => json['finished'] == true;
  /// The delivery to work on now: the next drop-off, parcels to take back last.
  String? get currentId => json['current_id'] == null ? null : '${json['current_id']}';
  List<Map<String, dynamic>> get stops => DispatchServer.listOf(json['stops']);

  Map<String, dynamic>? get current {
    for (final s in stops) {
      if ('${s['delivery_id']}' == currentId) return s;
    }
    return null;
  }

  static LatLng? point(Map<String, dynamic> s) => s['lat'] is num && s['lng'] is num
      ? LatLng((s['lat'] as num).toDouble(), (s['lng'] as num).toDouble()) : null;

  /// Delivered, cancelled or to be taken back: not a place to go to any more.
  static bool closed(Map<String, dynamic> s) =>
      const ['delivered', 'cancelled', 'returned', 'not_available'].contains('${s['status']}');

  /// All drop-offs still count, so the earnings of the whole trip are certain.
  bool get complete => stops.every((s) => s['status'] != 'cancelled');

  /// The same colour, lighter on the dark screen, so that it can be read.
  static Color readable(BuildContext context, Color c) =>
      Theme.of(context).brightness == Brightness.dark ? Color.lerp(c, Colors.white, 0.55)! : c;

  static const numbers = [Icons.looks_one, Icons.looks_two, Icons.looks_3];
  static IconData number(Object? stop) => numbers[(((stop as num?)?.toInt() ?? 1) - 1).clamp(0, 2)];

  static ({String text, Color color, IconData icon}) statusOf(Map<String, dynamic> s) {
    const green = Color(0xFF187344), red = Color(0xFFA34A16), blue = Color(0xFF1656A0);
    if (s['status'] == 'cancelled') return (text: 'Cancelled', color: Colors.grey, icon: Icons.cancel_outlined);
    if (s['status'] == 'delivered') return (text: 'Delivered', color: green, icon: Icons.check_circle);
    if (s['status'] == 'returned') return (text: 'Returned to the sender', color: red, icon: Icons.assignment_return_outlined);
    if (s['status'] == 'not_available') {
      return switch ('${s['phase']}') {
        'handed_back' => (text: 'Given back · the sender must confirm', color: red, icon: Icons.assignment_return_outlined),
        'returning' => (text: 'Not available · take back to the sender', color: red, icon: Icons.assignment_return_outlined),
        'second_try' => (text: 'Try again next', color: blue, icon: Icons.replay),
        _ => (text: 'Not available', color: red, icon: Icons.person_off_outlined),
      };
    }
    if (s['status'] == 'on_the_way') return (text: s['second_try'] == true ? 'Second try · going there now' : 'Going there now', color: blue, icon: Icons.two_wheeler);
    return (text: s['phase'] == 'next' ? 'Next' : 'To deliver', color: const Color(0xFF6B7280), icon: Icons.schedule);
  }
}

/// What the rider earned with a finished delivery (0 when it was cancelled or given to someone else).
class RiderPay {
  static num round(num v) => (v * 100).round() / 100;

  static num of(Map<String, dynamic> r) {
    // The server adds up the drop-off, a second try and the ride back. A returned parcel counts once the sender confirms.
    if (!const ['delivered', 'returned'].contains('${r['status']}') || '${r['offer_status']}' != 'completed') return 0;
    return (r['rider_earnings_gmd'] as num?) ?? 0;
  }

  /// "85% of D350"
  static String share(num earnings, num fee) => fee == 0 ? '' : '${(earnings / fee * 100).round()}% of ${gmd(fee)}';
}

/// "Your earnings": for a trip the whole amount first, then this drop-off's part.
class RiderEarningsLine extends StatelessWidget {
  const RiderEarningsLine({super.key, required this.data});
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final trip = RiderTrip.of(data);
    num part(String key) => (data[key] as num?) ?? 0;
    final drop = part('earnings_drop_gmd'), retry = part('earnings_retry_gmd'), back = part('earnings_return_gmd');
    final whole = part('trip_earnings_gmd');
    final fee = trip?.legFee ?? (data['fee_gmd'] as num?) ?? 0;
    // Returned before 25 Dec 2026: only a part of the old return charge.
    final old = '${data['handover_type']}' == 'returned' && ((data['return_fee_gmd'] as num?) ?? 0) > 0;
    const bold = TextStyle(fontSize: 16, fontWeight: FontWeight.bold);
    final small = Theme.of(context).textTheme.bodyMedium;
    if (old) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Your earnings: ${gmd(RiderPay.of(data))}', style: bold),
        Text('your part of the return charge ${gmd((data['return_fee_gmd'] as num?) ?? 0)}', style: small),
      ]);
    }
    final extra = <Widget>[
      if (retry > 0) Text('Second try: ${gmd(retry)}', style: small),
      if (back > 0) Text('Ride back to the sender: ${gmd(back)} (paid by SmileYobu)', style: small),
    ];
    if (trip == null || !trip.complete) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Your earnings${trip == null ? '' : ' for drop-off ${trip.stop}'}: ${gmd(RiderPay.round(drop + retry + back))}', style: bold),
        if (RiderPay.share(drop, fee).isNotEmpty) Text(RiderPay.share(drop, fee), style: small),
        ...extra,
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Your earnings for the whole trip: ${gmd(whole)}', style: bold),
      Text('${trip.count} drop-offs · price of the trip ${gmd(trip.total)}', style: small),
      Text('This drop-off: ${gmd(drop)} (${RiderPay.share(drop, fee)})', style: small),
      ...extra,
    ]);
  }
}

/// The drop-offs of a trip in riding order, with their status.
class RiderStopsList extends StatelessWidget {
  const RiderStopsList({super.key, required this.trip, this.offer = false});
  final RiderTrip trip;
  /// Before accepting: places and distances only (no names, no status).
  final bool offer;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    for (final s in trip.stops) Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(radius: 13,
          backgroundColor: !offer && RiderTrip.closed(s) ? Colors.grey : const Color(0xFF1B2A4A),
          child: Text('${s['stop']}', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold))),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (!offer) Text(nameFor(s['recipient_name']),
            style: TextStyle(fontWeight: '${s['delivery_id']}' == trip.currentId ? FontWeight.w800 : FontWeight.w600)),
          Text('${s['label'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis),
          if (offer && s['leg_km'] is num) Text('${(s['leg_km'] as num).toStringAsFixed(1)} km from '
              '${s['stop'] == 1 ? 'the pickup' : 'drop-off ${((s['stop'] as num?) ?? 2).toInt() - 1}'}',
            style: Theme.of(context).textTheme.bodySmall),
          if (!offer) Row(children: [
            Icon(RiderTrip.statusOf(s).icon, size: 16, color: RiderTrip.readable(context, RiderTrip.statusOf(s).color)),
            const SizedBox(width: 4),
            Flexible(child: Text(RiderTrip.statusOf(s).text,
              style: TextStyle(color: RiderTrip.readable(context, RiderTrip.statusOf(s).color), fontWeight: FontWeight.w600))),
          ]),
        ])),
      ]),
    ),
  ]);
}

/// The whole trip on a small map: pickup and numbered drop-offs with the road.
class RiderTripMap extends StatefulWidget {
  const RiderTripMap({super.key, required this.pickup, required this.trip, this.height = 150});
  final LatLng pickup;
  final RiderTrip trip;
  final double height;
  @override
  State<RiderTripMap> createState() => _RiderTripMapState();
}

class _RiderTripMapState extends State<RiderTripMap> {
  List<LatLng> get _points => [
    widget.pickup,
    for (final s in widget.trip.stops) if (RiderTrip.point(s) != null) RiderTrip.point(s)!,
  ];
  late Future<List<LatLng>?> road = RoutingService.routeThrough(_points);
  late String _shown = _points.join('|');

  @override
  void didUpdateWidget(covariant RiderTripMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final now = _points.join('|');
    if (now != _shown) {
      _shown = now;
      road = RoutingService.routeThrough(_points);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<LatLng>?>(
    future: road,
    builder: (context, snapshot) {
      final roads = snapshot.data;
      final points = _points;
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(height: widget.height, child: IgnorePointer(child: SyMap(
          key: ValueKey('$_shown-${roads?.length ?? 0}'),
          center: widget.pickup, zoom: 13, interactive: false,
          fitPoints: [...points, ...?roads],
          lines: [
            if (roads != null) SyLine(roads, width: 4)
            else if (snapshot.connectionState == ConnectionState.done) SyLine(points, width: 3, dotted: true),
          ],
          markers: [
            SyMarker(widget.pickup, Icons.radio_button_checked, const Color(0xFFB45309), id: 'pickup'),
            for (final s in widget.trip.stops) if (RiderTrip.point(s) != null)
              SyMarker(RiderTrip.point(s)!, RiderTrip.number(s['stop']), const Color(0xFFB42318), id: 'stop${s['stop']}'),
          ],
        ))),
      );
    },
  );
}

/// One line in the rider's lists: a normal delivery, or all drop-offs of one trip together.
class RiderJob {
  RiderJob(this.rows);
  final List<Map<String, dynamic>> rows;

  Map<String, dynamic> get first => rows.first;
  RiderTrip? get trip => RiderTrip.of(first);
  num get pay => RiderPay.round(rows.fold<num>(0, (sum, r) => sum + RiderPay.of(r)));

  /// Rows of the same trip (and the same outcome: kept or given back) become one job.
  static List<RiderJob> group(List<Map<String, dynamic>> rows) {
    final jobs = <String, RiderJob>{};
    for (final r in rows) {
      final trip = RiderTrip.of(r);
      final lost = '${r['offer_status']}' == 'released';
      final key = trip == null ? '${r['offer_id'] ?? r['delivery_id']}' : '${trip.id}|$lost';
      final job = jobs[key];
      if (job == null) {
        jobs[key] = RiderJob([r]);
      } else if (job.rows.every((x) => x['delivery_id'] != r['delivery_id'])) {
        job.rows.add(r);
      }
    }
    for (final j in jobs.values) {
      j.rows.sort((a, b) => (RiderTrip.of(a)?.stop ?? 1).compareTo(RiderTrip.of(b)?.stop ?? 1));
    }
    return jobs.values.toList();
  }
}
