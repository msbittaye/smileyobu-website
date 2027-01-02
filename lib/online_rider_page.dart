import 'dart:async';

import 'i18n/material.dart';
import 'reading_help.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'current_location.dart';
import 'finance_widgets.dart';
import 'goods_payment.dart';
import 'brand_title.dart';
import 'info_button.dart';
import 'offer_alert.dart';
import 'reason_dialog.dart';
import 'rider_documents_page.dart' show DocumentsNotice;
import 'online_rider_delivery.dart';
import 'rider_hub.dart' show OfferRouteMap;
import 'rider_position.dart';
import 'rider_trip.dart';
import 'permissions_card.dart';
import 'push_service.dart';
import 'supabase/dispatch_server.dart';
import 'supabase/server_pace.dart';
import 'update_notice.dart';
import 'service_hours.dart';

/// Pilot only: a fixed position for testing when the phone is not in the
/// service area (or to try different distances).
class RiderTestPlace {
  const RiderTestPlace(this.name, this.point);
  final String name;
  final LatLng point;

  static const all = <RiderTestPlace>[
    RiderTestPlace('Westfield, Serrekunda', LatLng(13.4530, -16.6775)),
    RiderTestPlace('Banjul', LatLng(13.4549, -16.5790)),
    RiderTestPlace('Brikama', LatLng(13.2714, -16.6494)),
  ];

  static RiderTestPlace? byName(String? name) {
    for (final place in all) {
      if (place.name == name) return place;
    }
    return null;
  }
}

/// The real rider screen (pilot step 2): go online, share position, receive
/// offers from the server and accept or decline them.
class OnlineRiderPage extends StatefulWidget {
  const OnlineRiderPage({super.key, this.embedded = false, this.header});

  /// Shown as the rider's Home tab (no own app bar).
  final bool embedded;

  /// Greeting shown at the top of the rider's Home (e.g. "Hello, Muhammed").
  final Widget? header;

  @override
  State<OnlineRiderPage> createState() => _OnlineRiderPageState();
}

class _OnlineRiderPageState extends State<OnlineRiderPage> {
  static const _testPlaceKey = 'spectrum_rider_test_place';

  Map<String, dynamic>? state;
  String? error;
  bool loading = true;
  bool busy = false;
  bool _beating = false;

  LatLng? position;
  RiderTestPlace? testPlace;
  StreamSubscription<Position>? _gps;
  Timer? _poll;
  Timer? _second;

  /// Last successful answer from the server (shown to the rider).
  DateTime? _lastOk;

  /// When the current offer runs out, on this phone's clock.
  DateTime? _deadline;
  String? _alertedOfferId;
  String? _answeredOfferId;

  bool get online => state?['online'] == true;
  Map<String, dynamic>? get offer => DispatchServer.mapOrNull(state?['offer']);
  Map<String, dynamic>? get active => DispatchServer.mapOrNull(state?['active']);

  int get secondsLeft {
    final deadline = _deadline;
    if (deadline == null) return 0;
    final left = deadline.difference(DateTime.now()).inSeconds;
    return left < 0 ? 0 : left;
  }

  @override
  void initState() {
    super.initState();
    _start();
    // Ask the server every 10 seconds while online; a notification about a new offer asks at once.
    _poll = Timer.periodic(const Duration(seconds: 10), (_) {
      if (online && !ServerPace.saving) _beat();
    });
    PushService.offers.addListener(_beat);
    // Countdown on the offer card.
    _second = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || offer == null) return;
      setState(() {});
      if (secondsLeft == 0) _beat();
    });
  }

  @override
  void dispose() {
    PushService.offers.removeListener(_beat);
    _poll?.cancel();
    _second?.cancel();
    _gps?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      testPlace = RiderTestPlace.byName(prefs.getString(_testPlaceKey));
    } catch (_) { /* No saved choice: use the phone's GPS. */ }
    await _beat();
    if (!mounted) return;
    setState(() => loading = false);
    if (!online) return;
    if (testPlace == null) {
      // Online since before this version: explain it once, or go offline.
      if (!await RiderPosition.explain(context)) {
        if (mounted) await _setOnline(false);
        return;
      }
      if (!mounted) return;
    }
    await _startPosition();
  }

  /// Position to send: the test place when chosen, otherwise the phone's GPS.
  Future<void> _startPosition({bool fix = true}) async {
    await _gps?.cancel();
    _gps = null;
    final place = testPlace;
    if (place != null) {
      position = place.point;
      return;
    }
    try {
      if (fix) position = await CurrentLocation.get();
      _gps = RiderPosition.stream().listen((p) => position = LatLng(p.latitude, p.longitude), onError: (Object _) {});
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  void _stopPosition() {
    _gps?.cancel();
    _gps = null;
  }

  Future<void> _beat() async {
    if (_beating || !mounted) return;
    _beating = true;
    try {
      final answer = await DispatchServer.riderHeartbeat(position?.latitude, position?.longitude);
      if (mounted) _apply(answer);
    } catch (e) {
      if (!mounted) return;
      final text = DispatchServer.friendly(e);
      setState(() => error = text);
      // Suspended or no longer a rider: stop sharing the position.
      if (text.contains('suspended') || text.contains('not an approved rider')) {
        setState(() => state = {...?state, 'online': false, 'offer': null});
        _stopPosition();
      }
    } finally {
      _beating = false;
    }
  }

  void _apply(Map<String, dynamic> answer) {
    final before = offer;
    final next = DispatchServer.mapOrNull(answer['offer']);
    final nextId = next == null ? null : '${next['offer_id']}';
    setState(() {
      state = answer;
      error = null;
      _lastOk = DateTime.now();
      _deadline = next == null ? null
          : DateTime.now().add(Duration(seconds: (next['seconds_left'] as num?)?.toInt() ?? 0));
    });
    if (answer['online'] != true) _stopPosition(); // e.g. after a change of vehicle
    if (nextId != null && nextId != _alertedOfferId) {
      _alertedOfferId = nextId;
      OfferAlert.play();
    }
    // The offer disappeared without an answer from this phone: it timed out.
    if (before != null && next == null && '${before['offer_id']}' != _answeredOfferId) {
      _snack('The offer ran out of time and went to another rider.');
    }
  }

  void _snack(String message) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _setOnline(bool value) async {
    if (busy) return;
    if (value && testPlace == null && !await RiderPosition.explain(context)) return;
    if (!mounted) return;
    setState(() { busy = true; error = null; });
    try {
      if (value) {
        final place = testPlace;
        position = place != null ? place.point : await CurrentLocation.get();
      }
      final answer = await DispatchServer.riderSetOnline(value, position?.latitude, position?.longitude);
      if (!mounted) return;
      _apply(answer);
      if (value) {
        await _startPosition(fix: false); // The position was just read above.
      } else {
        _stopPosition();
      }
    } catch (e) {
      if (!mounted) return;
      final text = DispatchServer.friendly(e);
      if (text.contains('inside The Gambia')) {
        await _chooseTestPlace(outside: true);
      } else {
        setState(() => error = text);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// Pilot only. Lets a tester use a fixed position instead of the phone's GPS.
  Future<void> _chooseTestPlace({bool outside = false}) async {
    final choice = await showDialog<String>(context: context, builder: (dialog) => SimpleDialog(
      title: Text(outside ? 'This phone is outside The Gambia' : 'Position for testing'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(outside
              ? 'Riders can only go online inside the service area. For testing, choose a test position:'
              : 'For the pilot only. Choose where the server should think this rider is:'),
        ),
        for (final place in RiderTestPlace.all) SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog, place.name),
          child: Text('Test position: ${place.name}'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog, ''),
          child: const Text('Use this phone\'s real GPS'),
        ),
      ],
    ));
    if (choice == null || !mounted) return;
    final place = RiderTestPlace.byName(choice);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (place == null) {
        await prefs.remove(_testPlaceKey);
      } else {
        await prefs.setString(_testPlaceKey, place.name);
      }
    } catch (_) { /* The choice still applies until the app is closed. */ }
    if (!mounted) return;
    setState(() => testPlace = place);
    if (online) {
      await _startPosition();
      await _beat();
    } else if (place != null) {
      _snack('Test position set. Now switch to online.');
    }
  }

  Future<void> _respond(bool accept) async {
    final current = offer;
    if (current == null || busy) return;
    String? reason;
    if (!accept) {
      final accepted = (state?['accepted_30d'] as num?)?.toInt() ?? 0;
      final answered = (state?['answered_30d'] as num?)?.toInt() ?? 0;
      reason = await showDialog<String>(context: context, builder: (_) => ReasonDialog(
        title: 'Decline this offer?', options: [if (Goods.of(current) != null) Goods.cannotPay, ...ReasonDialog.riderDecline],
        note: Goods.of(current) == null ? null : const Text('"I cannot pay the shop" does not lower your acceptance rate.',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        confirm: 'Decline offer', back: 'Go back',
        header: Column(children: [
          const Text('Lowers your acceptance rate'),
          Text('${answered == 0 ? '' : '${(accepted / answered * 100).round()}% '}→ ${(accepted / (answered + 1) * 100).round()}%',
            style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
          const Text('Among riders near the pickup, the one with the higher acceptance rate is asked first.', textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12)),
        ]),
      ));
      if (reason == null || !mounted) return;
    }
    setState(() => busy = true);
    try {
      final offerId = '${current['offer_id']}';
      final answer = await DispatchServer.riderRespond(offerId, accept, reason);
      if (!mounted) return;
      _answeredOfferId = offerId;
      final next = DispatchServer.mapOrNull(answer['state']);
      if (next != null) _apply(next);
      _snack('${answer['message'] ?? ''}');
      // Accepted: open the delivery on the full-screen map straight away (like Glovo).
      final job = active;
      if (accept && job != null && mounted) {
        await Navigator.push(context, MaterialPageRoute(builder: (_) => RiderDeliveryPage(
          deliveryId: '${job['delivery_id']}', initial: job)));
        _beat();
      }
    } catch (e) {
      if (mounted) _snack(DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  static LatLng? _point(Object? lat, Object? lng) =>
      lat is num && lng is num ? LatLng(lat.toDouble(), lng.toDouble()) : null;

  static String _money(Object? value) => value is num ? gmd(value) : '';

  Widget _place(IconData icon, String label, String? landmarks) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 20),
      const SizedBox(width: 8),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label),
        if (landmarks != null && landmarks.trim().isNotEmpty) ...[
          Text('Note: $landmarks', style: Theme.of(context).textTheme.bodySmall),
          TranslateLink(landmarks),
        ],
      ])),
    ]),
  );

  /// Cash to collect, large and easy to see; or "nothing to collect".
  /// Smaller phones (or large text): the offer is drawn more compactly, so
  /// Accept and Decline stay on screen without scrolling.
  bool get _compact {
    final size = MediaQuery.sizeOf(context);
    final text = MediaQuery.textScalerOf(context).scale(1);
    return size.height / text < 760;
  }

  Widget _paymentBox(Map<String, dynamic> r) {
    final method = '${r['payment_method'] ?? ''}';
    final timing = '${r['payment_timing'] ?? ''}';
    final fee = (r['fee_gmd'] as num?) ?? 0;
    if (method != 'Cash') {
      return Text(method.isEmpty ? 'Nothing to collect' : '$method · nothing to collect',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600));
    }
    if (_compact) {
      // One line: "CASH TO COLLECT  D150 · Pay at pickup".
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          const Expanded(child: Text('CASH TO COLLECT', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF806000)))),
          Text(gmd(fee), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Color(0xFF806000))),
          if (timing.isNotEmpty) Text(' · ${timing.replaceFirst('Pay ', '')}', style: const TextStyle(color: Color(0xFF806000))),
        ]),
      );
    }
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('CASH TO COLLECT', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF806000))),
        Text(gmd(fee), style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: Color(0xFF806000))),
        if (timing.isNotEmpty) Text(timing, style: const TextStyle(color: Color(0xFF806000))),
      ]),
    );
  }

  Widget _statusCard() {
    final scheme = Theme.of(context).colorScheme;
    final place = testPlace;
    final green = Colors.green.shade700;
    final last = _lastOk;
    final seconds = last == null ? null : DateTime.now().difference(last).inSeconds;
    return Card(
      color: online ? const Color(0xFFE7F6EC) : null,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: online ? green : scheme.outlineVariant, width: online ? 2 : 1)),
      child: Padding(padding: const EdgeInsets.fromLTRB(14, 10, 10, 10), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(online ? Icons.circle : Icons.circle_outlined, size: 14, color: online ? green : scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(online ? 'You are online' : 'You are offline',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: online ? const Color(0xFF0B4D22) : null)),
              Text(!online ? 'Go online to receive offers.'
                  : seconds == null || seconds <= 15 ? 'Connected · you can also use Google Maps'
                  : 'No answer for ${seconds}s. Check your internet.',
                style: TextStyle(fontSize: 12,
                  color: !online ? scheme.onSurfaceVariant
                      : seconds != null && seconds > 15 ? const Color(0xFFB42318) : const Color(0xFF0B4D22))),
            ])),
            const SizedBox(width: 8),
            SizedBox(height: 40, child: online
                ? OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFB42318),
                      side: const BorderSide(color: Color(0xFFB42318), width: 1.5),
                      padding: const EdgeInsets.symmetric(horizontal: 12)),
                    onPressed: busy || loading ? null : () => _setOnline(false),
                    icon: const Icon(Icons.power_settings_new, size: 18),
                    label: const Text('Go offline', style: TextStyle(fontWeight: FontWeight.bold)))
                : FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: green, foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14)),
                    onPressed: busy || loading ? null : () => _setOnline(true),
                    icon: const Icon(Icons.power_settings_new, size: 18),
                    label: Text(busy ? 'Going online…' : 'Go online', style: const TextStyle(fontWeight: FontWeight.bold)))),
          ]),
          if (place != null) Padding(
            padding: const EdgeInsets.only(top: 4, left: 22),
            child: Text('Test position: ${place.name}', style: const TextStyle(fontSize: 12, color: Color(0xFFB54708))),
          ),
        ],
      )),
    );
  }

  Widget _distance(IconData icon, String label, double? km, String? below) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(color: const Color(0xFFDCEBFF), borderRadius: BorderRadius.circular(10)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(icon, size: 16, color: const Color(0xFF1656A0)),
        const SizedBox(width: 4),
        Expanded(child: Text(label, style: const TextStyle(fontSize: 13, color: Color(0xFF1656A0)))),
      ]),
      Text(km == null ? '–' : '${km.toStringAsFixed(1)} km',
        style: TextStyle(fontSize: _compact ? 20 : 24, fontWeight: FontWeight.w800, color: const Color(0xFF1B2A4A))),
      if (below != null) Text(below, style: const TextStyle(fontSize: 13, color: Color(0xFF1B2A4A))),
    ]),
  );

  Widget _offerCard(Map<String, dynamic> r) {
    final scheme = Theme.of(context).colorScheme;
    final secs = secondsLeft;
    final pickup = _point(r['pickup_lat'], r['pickup_lng']);
    final drop = _point(r['destination_lat'], r['destination_lng']);
    final eta = (r['eta_minutes'] as num?)?.round();
    final away = (r['distance_km'] as num?)?.toDouble();
    final km = (r['estimated_km'] as num?)?.toDouble();
    final trip = RiderTrip.of(r);
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFF59E0B), width: 2)),
      child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Chip(avatar: const Icon(Icons.two_wheeler, size: 18),
              label: Text(trip == null ? 'New delivery offer' : 'New trip · ${trip.count} drop-offs'),
              visualDensity: VisualDensity.compact),
            const Spacer(),
            Text('${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ]),
          Text(_money(r['rider_earnings_gmd']),
            style: TextStyle(fontSize: _compact ? 42 : 56, fontWeight: FontWeight.w800, height: 1.1)),
          Text(trip == null ? 'Your earnings' : 'Your earnings for the whole trip (all ${trip.count} drop-offs)',
            style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          // Both distances, before the rider decides.
          IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: _distance(Icons.radio_button_checked, 'To the pickup', away, eta == null ? null : 'about $eta min')),
            const SizedBox(width: 8),
            Expanded(child: _distance(Icons.place, trip == null ? 'Pickup to drop-off' : 'Whole trip', km,
              '${r['parcel_size'] ?? 'Package'}${r['fragile'] == true ? ' · Fragile' : ''}')),
          ])),
          if (pickup != null && drop != null) Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: trip != null ? RiderTripMap(pickup: pickup, trip: trip, height: _compact ? 110 : 150)
                : OfferRouteMap(pickup: pickup, drop: drop, height: _compact ? 110 : 150),
          ),
          _place(Icons.radio_button_checked, '${r['pickup_label'] ?? ''}', '${r['pickup_landmarks'] ?? ''}'),
          if (trip != null) RiderStopsList(trip: trip, offer: true)
          else _place(Icons.place, '${r['destination_label'] ?? ''}', '${r['destination_landmarks'] ?? ''}'),
          const SizedBox(height: 6),
          _paymentBox(r),
          if (Goods.of(r) case final g?) GoodsRiderBox(goods: g, offer: true),
          SizedBox(height: _compact ? 10 : 14),
          SizedBox(height: _compact ? 48 : 56, child: Row(children: [
            Expanded(child: OutlinedButton(
              style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFB42318),
                side: const BorderSide(color: Color(0xFFB42318), width: 1.5), minimumSize: const Size(0, 56),
                padding: const EdgeInsets.symmetric(horizontal: 8)),
              onPressed: busy ? null : () => _respond(false),
              child: const FittedBox(fit: BoxFit.scaleDown,
                child: Text('Decline', maxLines: 1, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
            )),
            const SizedBox(width: 10),
            Expanded(flex: 2, child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white,
                minimumSize: const Size(0, 56)),
              onPressed: busy || secs == 0 ? null : () => _respond(true),
              child: const Text('Accept', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            )),
          ])),
        ],
      )),
    );
  }

  Widget _waitingCard() {
    final accepted = (state?['accepted_30d'] as num?)?.toInt() ?? 0;
    final answered = (state?['answered_30d'] as num?)?.toInt() ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(children: [
        Icon(Icons.notifications_active_outlined, size: 40, color: Colors.green.shade700),
        const SizedBox(height: 12),
        const Text('Waiting for delivery offers', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        const Text('You will hear a sound when one arrives.', textAlign: TextAlign.center),
        if (answered > 0) Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Acceptance rate (30 days): ${(accepted * 100 / answered).round()}% · $accepted of $answered',
            style: Theme.of(context).textTheme.bodySmall),
        ),
      ]),
    );
  }

  static const _howItWorks = 'Go online to receive delivery offers. While you are online, your position is shared with SmileYobu, '
      'also when Google Maps is open or the screen is off. Go offline to stop it. '
      'The riders nearest to the pickup are asked first; among them, the one with the best acceptance rate. '
      'You have 2 minutes to answer. When the app is closed, a notification tells you about a new offer.';

  Widget _testMenu() => PopupMenuButton<String>(
    tooltip: tr('More'),
    onSelected: (_) => _chooseTestPlace(),
    itemBuilder: (_) => const [
      PopupMenuItem(value: 'test', child: Text('Position for testing (pilot)')),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final currentOffer = offer;
    final currentActive = active;
    final problem = error;
    final content = loading
        ? const Center(child: CircularProgressIndicator())
        : ListView(padding: const EdgeInsets.all(16), children: [
            if (widget.embedded) Row(children: [
              Expanded(child: widget.header ?? const Text('Rider', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold))),
              const InfoButton(_howItWorks, title: 'How this works'),
              _testMenu(),
            ]),
            _statusCard(),
            if (currentOffer == null && currentActive == null) const ClosedNotice(rider: true),
            if (currentOffer == null && currentActive == null) const UpdateNotice(),
            if (currentOffer == null) const PermissionsCard(rider: true, home: true),
            if (currentOffer == null && currentActive == null) const DocumentsNotice(),
            if (problem != null) Card(
              color: const Color(0xFFFFF4E5),
              child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
                const Icon(Icons.warning_amber, color: Color(0xFFB54708)),
                const SizedBox(width: 8),
                Expanded(child: Text(problem, style: const TextStyle(color: Color(0xFF7A2E0E)))),
              ])),
            ),
            if (currentOffer != null) _offerCard(currentOffer),
            if (currentActive != null) RiderDeliveryFlow(
              key: ValueKey('active-${currentActive['delivery_id']}'),
              data: currentActive,
              compact: true,
              onChanged: (_) => _beat(),
              onOpen: () async {
                await Navigator.push(context, MaterialPageRoute(builder: (_) => RiderDeliveryPage(
                  deliveryId: '${currentActive['delivery_id']}', initial: currentActive)));
                _beat();
              },
            ),
            if (online && currentOffer == null && currentActive == null && problem == null) _waitingCard(),
          ]);
    if (widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(title: const BrandTitle(suffix: 'Rider'), actions: [
        const InfoButton(_howItWorks, title: 'How this works'),
        _testMenu(),
      ]),
      body: content,
    );
  }
}
