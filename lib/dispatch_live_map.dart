import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'google_maps_service.dart';
import 'online_bookings_page.dart' show DispatchBoard, DispatchBookingPage;
import 'online_chat_page.dart';
import 'phone_box.dart' show PhoneRule;
import 'supabase/dispatch_server.dart';
import 'sy_map.dart';

/// Dispatch: where every rider with an order is, where he is going and how long it takes.
class DispatchLiveMapPage extends StatefulWidget {
  const DispatchLiveMapPage({super.key, this.riderId});
  /// Opened from a rider or a booking: this rider is chosen.
  final String? riderId;
  @override
  State<DispatchLiveMapPage> createState() => _DispatchLiveMapPageState();
}

class _DispatchLiveMapPageState extends State<DispatchLiveMapPage> {
  static const _center = LatLng(13.4432, -16.6781);
  static const _far = Distance();
  final map = SyMapController();
  List<Map<String, dynamic>>? riders;
  String? error, chosen;
  bool all = false, _loading = false, _shown = false;
  Timer? timer;

  /// The road of the chosen rider; asked again only after 300 m or a new destination (saves map costs).
  List<LatLng>? road;
  int? minutes;
  double? km;
  LatLng? _from, _to;
  int _ask = 0;

  @override
  void initState() {
    super.initState();
    chosen = widget.riderId;
    all = widget.riderId != null;
    _load();
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused) _load();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  static LatLng? _p(Object? lat, Object? lng) => lat is num && lng is num ? LatLng(lat.toDouble(), lng.toDouble()) : null;
  static LatLng? _at(Map<String, dynamic> r) => _p(r['lat'], r['lng']);
  static Map<String, dynamic>? _job(Map<String, dynamic> r) => DispatchServer.mapOrNull(r['delivery']);
  static bool _toPickup(Map<String, dynamic> d) => d['returning'] == true || d['collected_at'] == null;
  static LatLng? _target(Map<String, dynamic> d) =>
      _toPickup(d) ? _p(d['pickup_lat'], d['pickup_lng']) : _p(d['drop_lat'], d['drop_lng']);
  static String _short(Object? label) => '${label ?? ''}'.split(',').first.trim();

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final r = await DispatchServer.liveMap();
      if (!mounted) return;
      setState(() { riders = r; error = null; });
      _route();
      if (!_shown) {
        _shown = true;
        final first = r.where((x) => x['user_id'] == chosen).toList();
        if (first.isNotEmpty) _choose(first.first);
      }
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    } finally {
      _loading = false;
    }
  }

  void _choose(Map<String, dynamic> r) {
    if (chosen != r['user_id'] || road == null) {
      setState(() { chosen = '${r['user_id']}'; road = null; minutes = null; km = null; _from = null; _to = null; });
    }
    final at = _at(r);
    if (at != null) map.move(at, 14);
    _route();
  }

  Future<void> _route() async {
    final r = (riders ?? const <Map<String, dynamic>>[]).where((x) => x['user_id'] == chosen).toList();
    final d = r.isEmpty ? null : _job(r.first);
    final from = r.isEmpty ? null : _at(r.first), to = d == null ? null : _target(d);
    if (from == null || to == null) {
      if (road != null) setState(() { road = null; minutes = null; km = null; });
      return;
    }
    if (_to == to && _from != null && _far.as(LengthUnit.Meter, _from!, from) < 300) return;
    _from = from;
    _to = to;
    final ask = ++_ask;
    final bicycle = r.first['vehicle'] == 'bicycle';
    try {
      final way = await GoogleMapsService.route([from, to], traffic: true);
      if (!mounted || ask != _ask) return;
      setState(() {
        road = way?.points;
        km = way?.km;
        // A bicycle needs about 4 minutes for 1 km.
        minutes = way == null ? null : bicycle ? (way.km * 4).ceil() : way.minutes;
      });
    } catch (_) { /* The map shows a dotted line. */ }
  }

  static String _stage(Map<String, dynamic> d) {
    final drop = _short(d['drop_label']), pickup = _short(d['pickup_label']);
    if (d['returning'] == true) return 'Taking the package back to the sender · $pickup';
    if (d['collected_at'] == null) return d['arrived_pickup'] == true ? 'At the pickup · $pickup' : 'On the way to the pickup · $pickup';
    if (d['status'] == 'not_available') return 'Receiver not available · $drop';
    return d['arrived_drop'] == true ? 'At the drop-off · $drop' : 'On the way to the drop-off · $drop';
  }

  /// What Dispatch should look at, or null.
  static String? _warning(Map<String, dynamic> r) {
    final seen = (r['seconds_since_seen'] as num?)?.toInt();
    if (_at(r) == null) return 'No position yet';
    if (seen != null && seen > 120) return 'Position from ${seen < 7200 ? '${seen ~/ 60} minutes' : '${seen ~/ 3600} hours'} ago';
    final d = _job(r);
    final still = (r['still_minutes'] as num?)?.toInt() ?? 0;
    final waiting = d == null || (_toPickup(d) ? d['arrived_pickup'] == true && d['returning'] != true : d['arrived_drop'] == true)
        || d['status'] == 'not_available';
    if (!waiting && still >= 5) return 'Has not moved for $still minutes';
    return null;
  }

  Future<void> _openBooking(Map<String, dynamic> d) async {
    await DispatchBoard.instance.refresh();
    if (!mounted) return;
    final match = DispatchBoard.instance.deliveries.where((x) => '${x['id']}' == '${d['id']}').toList();
    if (match.isNotEmpty) {
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => DispatchBookingPage(r: match.first)));
    }
  }

  Widget _card(Map<String, dynamic> r) {
    final d = _job(r), warning = _warning(r), selected = chosen == r['user_id'];
    final phone = '${r['phone'] ?? ''}';
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? const Color(0xFFF59E0B) : Colors.transparent, width: 2)),
      child: InkWell(borderRadius: BorderRadius.circular(12), onTap: () => _choose(r), child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8), child: Row(children: [
          Icon(r['vehicle'] == 'bicycle' ? Icons.pedal_bike : Icons.two_wheeler,
            color: warning != null ? const Color(0xFFB54708) : const Color(0xFF187344)),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${r['name']}${d == null ? '' : ' · ${d['reference']}'}', style: const TextStyle(fontWeight: FontWeight.bold)),
            Text(d == null ? 'Free, waiting for offers' : _stage(d)),
            if (d != null && d['stop'] != null) Text('Drop-off ${d['stop']} of ${d['stops']}', style: Theme.of(context).textTheme.bodySmall),
            if (selected && minutes != null) Text('About $minutes min · ${km?.toStringAsFixed(1)} km',
              style: const TextStyle(color: Color(0xFF1656A0), fontWeight: FontWeight.w600)),
            if (warning != null) Text(warning, style: const TextStyle(color: Color(0xFFB54708), fontWeight: FontWeight.w600)),
          ])),
          if (d != null) IconButton(tooltip: 'Messages', icon: const Icon(Icons.chat_bubble_outline),
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => OnlineChatPage(
              deliveryId: '${d['id']}', title: 'Messages · ${d['reference']}')))),
          if (d != null) IconButton(tooltip: 'Open the booking', icon: const Icon(Icons.receipt_long_outlined), onPressed: () => _openBooking(d)),
          if (phone.isNotEmpty) IconButton(tooltip: 'Call the rider', icon: const Icon(Icons.call),
            onPressed: () => launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(phone)))),
        ]))));
  }

  @override
  Widget build(BuildContext context) {
    final list = (riders ?? const <Map<String, dynamic>>[]).where((r) => all || _job(r) != null).toList();
    final markers = <SyMarker>[], lines = <SyLine>[];
    for (final r in list) {
      final at = _at(r), d = _job(r), id = '${r['user_id']}', selected = id == chosen;
      if (d != null) {
        final target = _target(d);
        // Everybody: a dotted line to where the rider is going. The chosen one: the real road.
        if (at != null && target != null) {
          lines.add(selected && (road?.length ?? 0) > 1 ? SyLine(road!, width: 6)
              : SyLine([at, target], width: selected ? 5 : 3, dotted: true));
        }
        if (selected) {
          final pickup = _p(d['pickup_lat'], d['pickup_lng']);
          if (pickup != null) markers.add(SyMarker(pickup, Icons.radio_button_checked, const Color(0xFF187344), id: 'pickup', title: 'Pickup'));
          final stops = DispatchServer.listOf(d['all_stops']);
          if (stops.isEmpty) {
            final drop = _p(d['drop_lat'], d['drop_lng']);
            if (drop != null) markers.add(SyMarker(drop, Icons.place, const Color(0xFFB42318), id: 'drop', title: 'Drop-off'));
          } else {
            for (final s in stops) {
              final p = _p(s['lat'], s['lng']);
              if (p != null) {
                markers.add(SyMarker(p, Icons.place, s['done'] == true ? const Color(0xFF667085) : const Color(0xFFB42318),
                  id: 'drop-${s['stop']}', title: 'Drop-off ${s['stop']}'));
              }
            }
          }
        } else if (target != null) {
          markers.add(SyMarker(target, Icons.place, const Color(0xFF667085), id: 'to-$id', title: '${r['name']} is going here'));
        }
      }
      if (at != null) {
        markers.add(SyMarker(at, r['vehicle'] == 'bicycle' ? Icons.pedal_bike : Icons.two_wheeler, const Color(0xFFF59E0B),
          id: 'rider-$id', round: true, title: '${r['name']}', onTap: () => _choose(r)));
      }
    }
    final points = [for (final r in list) if (_at(r) case final p?) p];
    return Scaffold(
      appBar: AppBar(title: const Text('Live map'), actions: [
        IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load)]),
      body: Column(children: [
        Expanded(flex: 3, child: riders == null
            ? Center(child: error == null ? const CircularProgressIndicator() : Text(error!, textAlign: TextAlign.center))
            : SyMap(center: points.isEmpty ? _center : points.first, zoom: 12, controller: map, markers: markers, lines: lines, fitPoints: points)),
        Expanded(flex: 2, child: ListView(padding: const EdgeInsets.all(8), children: [
          Wrap(spacing: 8, children: [
            ChoiceChip(label: const Text('With an order'), selected: !all, onSelected: (_) => setState(() => all = false)),
            ChoiceChip(label: const Text('All online'), selected: all, onSelected: (_) => setState(() => all = true)),
          ]),
          if (error != null && riders != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
          if (riders != null && list.isEmpty) Padding(padding: const EdgeInsets.all(16),
            child: Text(all ? 'No rider is online right now.' : 'No rider has an order right now.', textAlign: TextAlign.center)),
          for (final r in list) _card(r),
        ])),
      ]),
    );
  }
}
