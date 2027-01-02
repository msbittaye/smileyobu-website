import 'dart:async';

import 'package:app_links/app_links.dart';
import 'info_button.dart';
import 'i18n/material.dart';
import 'reading_help.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'online_status_line.dart' show LiveRiderMap;
import 'supabase/delivery_server.dart';
import 'supabase/dispatch_server.dart';
import 'sy_map.dart';
import 'trip_stops.dart';
import 'phone_box.dart' show PhoneRule;

/// Tracking links (https://smileyobu.com/track.html?t=…) that open in the app.
class TrackingLinks {
  static StreamSubscription<Uri>? _links;
  static String? _last;
  static DateTime? _lastAt;

  /// The secret code in a SmileYobu tracking link, or null for any other link.
  static String? tokenOf(Uri uri) {
    final host = uri.host.toLowerCase();
    if (uri.scheme != 'https' || (host != 'smileyobu.com' && host != 'www.smileyobu.com')) return null;
    if (uri.path != '/track.html' && uri.path != '/track') return null;
    final t = uri.queryParameters['t'] ?? '';
    return RegExp(r'^[0-9a-f]{40,}$').hasMatch(t) ? t : null;
  }

  /// Listens from the start of the app. No sign-in is needed to follow a delivery.
  static Future<void> start(GlobalKey<NavigatorState> navigator) async {
    if (_links != null) return;
    void open(Uri uri) {
      final token = tokenOf(uri);
      if (token == null) return;
      // The same link can be reported twice when it starts the app.
      final now = DateTime.now();
      if (token == _last && _lastAt != null && now.difference(_lastAt!) < const Duration(seconds: 4)) return;
      _last = token;
      _lastAt = now;
      _show(navigator, token);
    }
    try {
      final links = AppLinks();
      _links = links.uriLinkStream.listen(open, onError: (_) {});
      final first = await links.getInitialLink();
      if (first != null) open(first);
    } catch (_) {/* links then simply open in the browser */}
  }

  /// Waits for the first screen when the link has just started the app.
  static Future<void> _show(GlobalKey<NavigatorState> navigator, String token) async {
    for (var i = 0; i < 40 && navigator.currentState == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => SharedTrackingPage(token: token)));
  }
}

/// What the person who got a link sees: only that delivery (or the whole trip), no prices.
class SharedTrackingPage extends StatefulWidget {
  const SharedTrackingPage({super.key, required this.token});
  final String token;
  @override
  State<SharedTrackingPage> createState() => _SharedTrackingPageState();
}

class _SharedTrackingPageState extends State<SharedTrackingPage> {
  Map<String, dynamic>? data;
  bool loaded = false, offline = false, _saved = false;
  int? eta;
  String _place = '';
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 10), (_) => _load());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (data?['ended'] == true) return;
    try {
      final d = await DispatchServer.publicTrack(widget.token);
      if (!mounted) return;
      final place = '${d?['phase']}|${_current(d)?['stop']}';
      setState(() {
        if (place != _place) eta = null;
        _place = place;
        data = d; loaded = true; offline = false;
      });
      // Signed in: keep it under "Coming to me".
      if (!_saved && d != null && DeliveryServer.signedIn) {
        _saved = true;
        try {
          await DispatchServer.saveShared(widget.token);
        } catch (_) { _saved = false; }
      }
    } catch (_) {
      if (mounted) setState(() => offline = true);
    }
  }

  static Map<String, dynamic>? _current(Map<String, dynamic>? d) {
    for (final s in DispatchServer.listOf(d?['stops'])) {
      if (s['phase'] == 'on_the_way') return s;
    }
    return null;
  }

  static LatLng? _pt(Map? p) => p != null && p['lat'] is num && p['lng'] is num
      ? LatLng((p['lat'] as num).toDouble(), (p['lng'] as num).toDouble()) : null;

  @override
  Widget build(BuildContext context) {
    final d = data;
    final position = d == null || d['show_map'] != true ? null : _pt(d['rider_position'] as Map?);
    final target = d == null ? null : d['trip'] == true ? _pt(_current(d)) : _pt(d['destination'] as Map?);
    final rider = DispatchServer.mapOrNull(d?['rider']);
    final height = MediaQuery.sizeOf(context).height;
    return Scaffold(
      appBar: AppBar(title: const Text('Follow a delivery')),
      body: !loaded
          ? Center(child: offline ? const Text('No connection. Trying again…') : const CircularProgressIndicator())
          : Column(children: [
              if (position != null) SizedBox(height: height * 0.42, child: target != null
                  ? LiveRiderMap(key: ValueKey('$_place-map'), rider: position, drop: target, toPickup: false,
                      riderName: '${rider?['name'] ?? ''}', fullScreen: true, bicycle: rider?['model'] == 'Bicycle',
                      onEta: (m) { if (mounted && m != eta) setState(() => eta = m); })
                  : SyMap(center: position, zoom: 14, fitPoints: [position], markers: [
                      SyMarker(position, rider?['model'] == 'Bicycle' ? Icons.pedal_bike : Icons.two_wheeler, const Color(0xFFF59E0B), id: 'rider', round: true)])),
              Expanded(child: RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(20), children: [
                SharedDeliveryView(data: d, eta: eta),
                if (offline) const Padding(padding: EdgeInsets.only(top: 12), child: Text('No connection. Trying again…')),
              ]))),
            ]),
    );
  }
}

/// Status, arrival time and rider of a shared delivery.
class SharedDeliveryView extends StatelessWidget {
  const SharedDeliveryView({super.key, required this.data, this.eta});
  final Map<String, dynamic>? data;
  final int? eta;

  static String headline(Map<String, dynamic>? d, {int? eta}) {
    if (d == null) return 'This link is not valid';
    if (d['ended'] == true) {
      if (d['trip'] == true) return 'These deliveries have ended';
      return switch ('${d['status']}') {
        'delivered' => 'Delivered',
        'returned' => 'Returned to the sender',
        'cancelled' => 'Delivery cancelled',
        _ => 'This delivery has ended',
      };
    }
    final at = eta == null ? null : StopView.time(DateTime.now().add(Duration(minutes: eta)).toIso8601String());
    if (d['trip'] == true) {
      final stops = DispatchServer.listOf(d['stops']);
      final done = stops.where((s) => s['phase'] == 'delivered').length;
      return '$done of ${stops.length} delivered';
    }
    final status = '${d['status']}';
    if (status == 'submitted') return 'Finding a rider…';
    if (status == 'assigned' || status == 'heading_to_pickup') return 'The rider is collecting the package';
    return switch ('${d['phase']}') {
      'on_the_way' => d['arrived'] == true ? 'Your rider is here' : at == null ? 'On the way to you' : 'Arrives at about $at',
      'next' => at == null ? 'You are next' : 'Arrives at about $at',
      'waiting' => 'Your rider has other stops first',
      'not_available' || 'second_try' => 'The rider could not reach you',
      'returning' || 'handed_back' => 'Going back to the sender',
      _ => 'On the way',
    };
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    final rider = DispatchServer.mapOrNull(d?['rider']);
    final phase = '${d?['phase'] ?? ''}';
    final name = '${rider?['name'] ?? ''}'.trim();
    final photo = '${rider?['photo_url'] ?? ''}'.trim();
    final phone = '${rider?['phone'] ?? ''}'.trim();
    final bike = [rider?['plate'], rider?['colour'], rider?['model']]
        .map((e) => '${e ?? ''}'.trim()).where((e) => e.isNotEmpty && e != 'null').join(' · ');
    final note = d == null ? 'Ask the sender for a new link.'
        : d['ended'] == true ? 'Tracking links stop working when the delivery ends.'
        : phase == 'waiting' ? 'The map opens when your delivery is next.'
        : phase == 'not_available' || phase == 'returning' ? 'Are you there now? Please call the sender. The sender can ask the rider to come again.'
        : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(headline(d, eta: eta), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800, height: 1.15)),
      if ('${d?['recipient_name'] ?? ''}'.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4),
        child: Text('For ${d!['recipient_name']} · ${d['reference'] ?? ''}')),
      if (note != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(note)),
      if (rider != null) Padding(padding: const EdgeInsets.only(top: 18), child: Row(children: [
        CircleAvatar(radius: 32, backgroundColor: const Color(0xFFF59E0B),
          foregroundImage: photo.isEmpty || photo == 'null' ? null : NetworkImage(photo),
          child: Text(name.isEmpty ? '?' : name.substring(0, 1).toUpperCase(),
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Color(0xFF1B2A4A)))),
        const SizedBox(width: 14),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name.isEmpty ? 'Your rider' : nameFor(name), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          if (bike.isNotEmpty) Text(bike, style: const TextStyle(fontWeight: FontWeight.w600)),
        ])),
      ])),
      if (phone.isNotEmpty && phone != 'null') Padding(padding: const EdgeInsets.only(top: 16), child: SizedBox(height: 50,
        child: FilledButton.icon(
          onPressed: () => launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(phone))),
          icon: const Icon(Icons.call), label: Text('Call ${name.isEmpty ? 'the rider' : name}')))),
      if (d?['trip'] == true && d?['ended'] != true) Padding(padding: const EdgeInsets.only(top: 20),
        child: StopsList(stops: DispatchServer.listOf(d?['stops']))),
    ]);
  }
}

/// My deliveries → "Coming to me": deliveries other people send, saved from their links.
class ComingToMeList extends StatefulWidget {
  const ComingToMeList({super.key});
  @override
  State<ComingToMeList> createState() => _ComingToMeListState();
}

class _ComingToMeListState extends State<ComingToMeList> {
  List<Map<String, dynamic>>? rows;
  String? error;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 15), (_) => _load());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (!DeliveryServer.signedIn) return;
    try {
      final r = await DispatchServer.sharedWithMe();
      if (mounted) setState(() { rows = r; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _remove(Map<String, dynamic> r) async {
    try {
      await DispatchServer.removeShared('${r['delivery_id']}');
    } catch (_) {}
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final list = rows;
    return RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(12), children: [
      const InfoHeading('Packages that other people send to you', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        info: 'When someone sends you a package, they can share a SmileYobu link with you. Open the link on this phone. '
            'The delivery then shows here, and you can follow the rider on the map. '
            'Packages that you send yourself are under Active and Past.'),
      if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
      if (list == null && error == null && DeliveryServer.signedIn) const Padding(padding: EdgeInsets.only(top: 40),
        child: Center(child: CircularProgressIndicator())),
      if (!DeliveryServer.signedIn || (list != null && list.isEmpty)) const Padding(padding: EdgeInsets.fromLTRB(24, 48, 24, 24),
        child: Column(children: [
          Icon(Icons.move_to_inbox_outlined, size: 48, color: Color(0xFFF59E0B)),
          SizedBox(height: 12),
          Text('No package is on its way to you.', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.bold)),
          SizedBox(height: 8),
          Text('When someone sends you a package and shares the SmileYobu link, open the link on this phone. '
              'The delivery then shows here.', textAlign: TextAlign.center),
        ])),
      for (final r in list ?? const <Map<String, dynamic>>[]) Card(child: ListTile(
        leading: Icon(DispatchServer.mapOrNull(r['track'])?['ended'] == true ? Icons.inventory_2_outlined : Icons.two_wheeler,
          color: const Color(0xFF1656A0)),
        title: Text('From ${r['from_name'] ?? 'the sender'}', style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text('${SharedDeliveryView.headline(DispatchServer.mapOrNull(r['track']))}\n'
            '${r['whole_trip'] == true ? 'Whole trip' : 'For ${r['recipient_name'] ?? ''}'}'),
        isThreeLine: true,
        trailing: DispatchServer.mapOrNull(r['track'])?['ended'] == true
            ? IconButton(tooltip: tr('Remove from this list'), icon: const Icon(Icons.close), onPressed: () => _remove(r))
            : const Icon(Icons.chevron_right),
        onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SharedTrackingPage(token: '${r['token']}'))),
      )),
    ]));
  }
}
