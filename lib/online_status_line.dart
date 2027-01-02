import 'pay_online_card.dart';
import 'dart:async';

import 'info_button.dart';
import 'i18n/material.dart';
import 'reading_help.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'arrival_panels.dart';
import 'online_chat_page.dart';
import 'google_maps_service.dart';
import 'goods_payment.dart';
import 'location_services.dart';
import 'online_rider_delivery.dart' show DeliveryPhotoView;
import 'route_planner.dart';
import 'sy_map.dart';
import 'finance_widgets.dart' show gmd;
import 'trip_stops.dart';
import 'undelivered_panel.dart';
import 'supabase/customer_auth_service.dart';
import 'supabase/dispatch_server.dart';
import 'support_chat.dart';
import 'phone_box.dart' show PhoneRule;
import 'service_hours.dart';
import 'food_order_page.dart' show FoodCard;

/// Customer delivery page: "Saved online", followed by what the server says
/// about the search for a rider. Checks again every 10 seconds while open.
class OnlineStatusLine extends StatefulWidget {
  const OnlineStatusLine({super.key, required this.deliveryId, this.pickup, this.drop,
      this.fullScreen = false, this.details, this.reference = ''});
  final String deliveryId;
  final LatLng? pickup, drop;
  /// Bolt-style delivery screen: the map fills the screen and a panel slides up from the
  /// bottom with the essentials; [details] (the rest of the delivery page) are below them.
  final bool fullScreen;
  final Widget? details;
  final String reference;

  @override
  State<OnlineStatusLine> createState() => _OnlineStatusLineState();
}

class _OnlineStatusLineState extends State<OnlineStatusLine> {
  Map<String, dynamic>? status;
  Timer? timer;
  bool loading = false;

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

  /// The delivery on the screen; for a trip it moves on to the next stop by itself.
  late String _id = widget.deliveryId;

  Map<String, dynamic>? get _trip => DispatchServer.mapOrNull(status?['trip']);
  Map<String, dynamic> get _parcel => DispatchServer.mapOrNull(status?['parcel']) ?? const {};
  Map<String, dynamic> get _pickup {
    final p = DispatchServer.mapOrNull(status?['pickup']);
    if (p == null) return const {};
    // "Myself" with another phone number is still the person using this phone.
    final own = (CustomerAuthService().metadataName() ?? '').toLowerCase();
    return p['is_me'] == false && own.isNotEmpty && '${p['name'] ?? ''}'.trim().toLowerCase() == own ? {...p, 'is_me': true} : p;
  }
  /// Every stop (one for a normal delivery).
  List<Map<String, dynamic>> get _stops {
    final all = DispatchServer.listOf(_trip?['stops']);
    return all.isEmpty && _parcel.isNotEmpty ? [_parcel] : all;
  }
  String get _phase => '${_parcel['phase'] ?? ''}';

  bool get _beforePickup => const ['assigned', 'heading_to_pickup'].contains('${status?['status']}');
  /// When the rider reached the stop they are at now.
  /// Where an undelivered parcel goes back to: "you", or the name of the sender when that is somebody else.
  String get _backTo {
    final sender = '${_pickup['name'] ?? ''}'.trim();
    return _pickup['is_me'] != false ? 'you' : sender.isEmpty ? 'the sender' : sender;
  }

  DateTime? get _arrivedAt => DateTime.tryParse('${(_beforePickup ? _pickup['arrived_at']
      : status?['status'] == 'on_the_way' ? _parcel['arrived_at'] : null) ?? ''}')?.toLocal();

  bool get _finished {
    final t = _trip;
    if (t != null) return t['finished'] == true;
    return const ['delivered', 'cancelled', 'returned'].contains('${status?['status'] ?? ''}');
  }

  /// "2 of 3 delivered · D495 · Paid"
  static String summary(Map<String, dynamic> trip, bool paid) {
    final stops = DispatchServer.listOf(trip['stops']);
    final done = stops.where((s) => s['status'] == 'delivered').length;
    return '$done of ${stops.length} delivered · ${gmd((trip['total_gmd'] as num?) ?? 0)} · ${paid ? 'Paid' : 'Not paid yet'}';
  }

  /// Inside the full-screen page the page's own copy of this widget shows nothing.
  bool _hidden = false;
  int? _eta;
  final _map = SyMapController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hidden = !widget.fullScreen && TrackingScope.inside(context);
    if (_hidden) timer?.cancel();
  }

  Future<void> _load() async {
    if (loading || _finished || _hidden) return;
    loading = true;
    try {
      var answer = await DispatchServer.myDeliveryStatus(_id);
      // A trip: show the stop the rider works on now (after the last one: a parcel still to be confirmed).
      final trip = DispatchServer.mapOrNull(answer['trip']);
      if (trip != null) {
        final back = DispatchServer.listOf(trip['stops']).where((s) => s['phase'] == 'handed_back');
        final now = '${trip['current_id'] ?? (back.isEmpty ? trip['lead_id'] : back.first['delivery_id'])}';
        if (now != _id && now != 'null') {
          answer = await DispatchServer.myDeliveryStatus(now);
          _id = now;
        }
      }
      if (!mounted || answer.isEmpty) return;
      final before = '$_phase|${_parcel['delivery_id']}';
      setState(() {
        status = answer;
        if (before != '$_phase|${_parcel['delivery_id']}') _eta = null; // another place: a new arrival time
      });
    } catch (_) {
      // Keep the last known status; the next check may succeed.
    } finally {
      loading = false;
    }
  }

  String? get _detail {
    final s = status;
    if (s == null) return null;
    final rider = '${s['rider_name'] ?? ''}'.trim();
    switch ('${s['search_state']}') {
      case 'offering':
      case 'searching':
        return 'looking for a rider';
      case 'no_rider':
        return 'no rider is available right now';
      case 'scheduled':
        return 'scheduled';
      case 'awaiting_payment':
        return 'waiting for your payment';
      case 'awaiting_restaurant':
        return 'waiting for the restaurant';
      case 'cooking':
        return 'the food is being cooked';
      case 'assigned':
        return rider.isEmpty ? 'a rider has accepted' : 'accepted by $rider';
      case 'heading_to_pickup':
        return 'rider heading to the pickup';
      case 'collected':
        return 'package collected';
      case 'on_the_way':
        return 'on the way to the receiver';
      case 'not_available':
        return 'receiver not available';
      case 'returned':
        return 'returned to you';
      case 'delivered':
        return 'delivered';
      case 'cancelled':
        return 'cancelled';
      default:
        return null;
    }
  }

  /// After the end: who received each parcel, with the proof photo.
  Widget? _handoverInfo() {
    final s = status;
    if (s == null) return null;
    final ended = [for (final x in _stops) if (const ['delivered', 'returned', 'handed_back'].contains('${x['phase']}')) x];
    if (ended.isEmpty) return null;
    Widget one(Map<String, dynamic> x) {
      final name = '${x['recipient_name'] ?? 'the receiver'}';
      final owes = (x['owes_gmd'] as num?) ?? 0;
      final who = switch ('${x['phase']}') {
        'delivered' => x['handover_type'] == 'someone_else'
            ? 'Handed to ${x['handover_name'] ?? 'someone else'} (${x['handover_relationship'] ?? ''}) for $name, as agreed.'
            : 'Delivered to $name.',
        _ => '$name was not available. The package was brought back to $_backTo, free of charge.',
      };
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${_stops.length > 1 ? '${x['stop']}. ' : ''}$who', style: const TextStyle(fontWeight: FontWeight.w600)),
          if (owes > 0) Text('You still owe ${gmd(owes)}. SmileYobu will contact you.',
            style: const TextStyle(color: Color(0xFFB42318), fontWeight: FontWeight.w600)),
          if (x['delivery_photo_path'] != null) ...[
            const SizedBox(height: 6),
            DeliveryPhotoView(key: ValueKey('photo-${x['delivery_id']}'), path: '${x['delivery_photo_path']}'),
          ],
        ]),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 10),
      Text(ended.length == 1 ? 'Proof of delivery' : 'Proof of delivery for every receiver',
        style: const TextStyle(fontWeight: FontWeight.bold)),
      for (final x in ended) one(x),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (_hidden) return const SizedBox.shrink();
    if (widget.fullScreen) return _fullScreen(context);
    const green = Color(0xFF187344);
    final detail = _trip != null && _finished ? 'trip finished' : _detail;
    final warn = '${status?['search_state']}' == 'no_rider' || '${status?['search_state']}' == 'cancelled';
    final color = warn ? const Color(0xFFB54708) : green;
    final info = _handoverInfo();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_trip != null) StopsList(stops: _stops),
      if (info != null) info,
      const SizedBox(height: 10),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.cloud_done_outlined, size: 18, color: color),
        const SizedBox(width: 6),
        Expanded(child: Text(detail == null ? 'Saved online' : 'Saved online · $detail', style: TextStyle(color: color))),
      ]),
    ]);
  }

  // ---- Full-screen (Bolt-style) delivery view ----

  static String _at(int minutes) {
    final t = DateTime.now().add(Duration(minutes: minutes));
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  /// Unpaid online bookings are cancelled after a while: say until when.
  String? get _payBy {
    final t = DateTime.tryParse('${status?['pay_by'] ?? ''}')?.toLocal();
    if (t == null) return null;
    String two(int n) => n.toString().padLeft(2, '0');
    final now = DateTime.now();
    final day = t.year == now.year && t.month == now.month && t.day == now.day ? '' : '${two(t.day)}/${two(t.month)} ';
    return 'Please pay before $day${two(t.hour)}:${two(t.minute)}. After that the booking is cancelled.';
  }

  String get _reference => '${status?['reference'] ?? widget.reference}';

  /// One short headline instead of sentences: what matters now, with a time.
  String _headline() {
    final s = status;
    if (s == null) return 'Loading…';
    final st = '${s['status']}';
    if (_trip != null && _finished) {
      return _stops.every((x) => x['status'] == 'cancelled') ? 'Trip cancelled' : 'Trip finished';
    }
    if (st == 'cancelled') return 'Delivery cancelled';
    if (st == 'delivered') return 'Delivered';
    if (st == 'returned') return 'Your package is back';
    switch ('${s['search_state']}') {
      case 'offering':
      case 'searching':
        return 'Finding your rider…';
      case 'no_rider':
        return 'No rider available right now';
      case 'scheduled':
        return 'Scheduled';
      case 'awaiting_payment':
        return s['food'] is Map ? 'Pay, then the restaurant starts' : 'Pay to find your rider';
      case 'awaiting_restaurant':
        return 'The restaurant is looking at your order';
      case 'cooking':
        return 'Your food is being cooked';
    }
    // Exactly one line about what is happening now.
    final eta = _eta;
    final name = '${_parcel['recipient_name'] ?? 'the receiver'}';
    final me = _parcel['is_me'] == true;
    if (_beforePickup) {
      if (_arrivedAt != null) return 'Your rider is at the pickup';
      return eta == null ? 'Rider is coming to the pickup' : 'Rider arrives at ${_at(eta)}';
    }
    switch (_phase) {
      case 'on_the_way':
        if (_arrivedAt != null) return me ? 'Your rider is here' : 'Handing over to $name';
        final to = me ? 'to you' : 'to $name';
        final again = _parcel['second_try'] == true ? 'Second try: on' : 'On';
        return eta == null ? '$again the way $to' : '$again the way $to · ${_at(eta)}';
      case 'returning':
        return eta == null ? 'Your package is coming back' : 'Your package is back at ${_at(eta)}';
      case 'handed_back':
        return 'Please confirm the return';
      case 'not_available':
      case 'second_try':
        return '$name was not available';
    }
    if (st == 'collected') return _trip == null ? 'Package collected' : 'Packages collected';
    return 'Saved online';
  }

  /// Which link to share: one delivery (only that person's), or the whole trip.
  Future<void> _share() async {
    final open = [for (final s in _stops) if (!StopView.ended('${s['phase']}')) s];
    if (open.isEmpty) return;
    if (_trip == null) return _shareLink(open.first);
    final choice = await showModalBottomSheet<Object>(context: context, showDragHandle: true, isScrollControlled: true,
      builder: (sheet) => SafeArea(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('What do you want to share?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
          for (final s in open) ListTile(
            leading: CircleAvatar(radius: 15, backgroundColor: const Color(0xFF1B2A4A),
              child: Text('${s['stop']}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
            title: Text('Only the delivery for ${s['recipient_name'] ?? 'this person'}'),
            subtitle: const Text('Shows nothing about the other stops'),
            onTap: () => Navigator.pop(sheet, s)),
          const Divider(),
          ListTile(leading: const Icon(Icons.alt_route), title: const Text('Share whole trip'),
            subtitle: const Text('Shows all names and addresses'), onTap: () => Navigator.pop(sheet, 'trip')),
        ]))));
    if (choice == null || !mounted) return;
    if (choice is Map<String, dynamic>) return _shareLink(choice);
    final sure = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
      icon: const Icon(Icons.visibility_outlined, size: 36),
      title: const Text('Share the whole trip?'),
      content: Text('Anyone with this link sees the names and addresses of all ${_stops.length} receivers. '
          'To share with one receiver, choose only their delivery instead.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Go back')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Share whole trip')),
      ],
    ));
    if (sure == true && mounted) await _shareLink(null);
  }

  /// WhatsApp, SMS or copy. [stop] null = the whole trip.
  Future<void> _shareLink(Map<String, dynamic>? stop) async {
    String? token;
    try {
      final a = stop == null ? await DispatchServer.shareTrip(_id) : await DispatchServer.shareLink('${stop['delivery_id']}');
      token = '${a['token'] ?? ''}';
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
    if (token == null || token.isEmpty || !mounted) return;
    final url = '$trackingPage?t=$token';
    final text = stop == null ? 'Follow my SmileYobu deliveries live: $url'
        : 'Follow the SmileYobu delivery for ${stop['recipient_name'] ?? 'you'} live: $url';
    await showModalBottomSheet<void>(context: context, showDragHandle: true, builder: (sheet) => SafeArea(child: Column(
      mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text(stop == null
          ? 'The link shows all stops and the rider until the trip ends. No prices are shown.'
          : 'The link shows only this delivery, the rider and how to call the rider, until it ends. '
            'No prices are shown. The map appears when this delivery is next.')),
        ListTile(leading: const Icon(Icons.chat), title: const Text('Send by WhatsApp'), onTap: () {
          Navigator.pop(sheet);
          launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
        }),
        ListTile(leading: const Icon(Icons.sms_outlined), title: const Text('Send by SMS'), onTap: () {
          Navigator.pop(sheet);
          // An iPhone needs the "&".
          final mark = Theme.of(context).platform == TargetPlatform.iOS ? '&' : '';
          launchUrl(Uri.parse('sms:?${mark}body=${Uri.encodeComponent(text)}'));
        }),
        ListTile(leading: const Icon(Icons.copy), title: const Text('Copy link'), onTap: () {
          Clipboard.setData(ClipboardData(text: url));
          Navigator.pop(sheet);
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link copied')));
        }),
      ])));
  }

  /// Safety and help (shield button on the map, like Bolt).
  Future<void> _help() async {
    await showModalBottomSheet<void>(context: context, showDragHandle: true, builder: (sheet) => SafeArea(child: Column(
      mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text('Help and safety', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
        ListTile(leading: const Icon(Icons.local_police_outlined, color: Color(0xFFB42318)),
          title: const Text('Call the police (117)'),
          onTap: () => launchUrl(Uri(scheme: 'tel', path: '117'))),
        ListTile(leading: const Icon(Icons.local_hospital_outlined, color: Color(0xFFB42318)),
          title: const Text('Call an ambulance (116)'),
          onTap: () => launchUrl(Uri(scheme: 'tel', path: '116'))),
        ListTile(leading: const Icon(Icons.support_agent), title: const Text('Call SmileYobu'),
          onTap: () => launchUrl(Uri(scheme: 'tel', path: supportPhone))),
        ListTile(leading: const Icon(Icons.chat_bubble_outline), title: const Text('Write to SmileYobu Support'),
          subtitle: const Text('Your rider does not see this chat'),
          onTap: () {
            Navigator.pop(sheet);
            Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SupportChatPage()));
          }),
        ListTile(leading: const Icon(Icons.share_location), title: const Text('Share live tracking with someone you trust'),
          onTap: () { Navigator.pop(sheet); _share(); }),
      ])));
  }

  Widget _roundButton(IconData icon, String tip, VoidCallback onTap, {String? label}) => Material(
    color: Colors.white, elevation: 3, shape: const StadiumBorder(),
    child: InkWell(customBorder: const StadiumBorder(), onTap: onTap, child: Padding(
      padding: EdgeInsets.symmetric(horizontal: label == null ? 12 : 16, vertical: 12),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, color: const Color(0xFF1B2A4A), semanticLabel: tip),
        if (label != null) ...[const SizedBox(width: 8),
          Text(label, style: const TextStyle(color: Color(0xFF1B2A4A), fontWeight: FontWeight.w600))],
      ]))),
  );

  Widget _fullScreen(BuildContext context) {
    final s = status;
    final st = '${s?['status'] ?? ''}';
    final position = DispatchServer.mapOrNull(s?['rider_position']);
    final rider = DispatchServer.mapOrNull(s?['rider']);
    final underway = const ['assigned', 'heading_to_pickup', 'collected', 'on_the_way', 'not_available'].contains(st)
        && _phase != 'handed_back';
    final beforePickup = _beforePickup;
    // On the way back the rider goes to the sender again; while waiting for an answer nowhere.
    final back = _phase == 'returning';
    final waitingHere = st == 'not_available' && !back;
    final person = beforePickup ? _pickup : _parcel;
    final phones = person[beforePickup ? 'phones' : 'recipient_phones'];
    final drop = _parcel['lat'] is num && _parcel['lng'] is num
        ? LatLng((_parcel['lat'] as num).toDouble(), (_parcel['lng'] as num).toDouble()) : widget.drop;
    final lat = position?['lat'], lng = position?['lng'];
    final riderAt = lat is num && lng is num ? LatLng(lat.toDouble(), lng.toDouble()) : null;
    final height = MediaQuery.sizeOf(context).height;
    const sheetStart = 0.36;
    final top = MediaQuery.paddingOf(context).top;

    final map = riderAt != null && underway && !waitingHere
        ? LiveRiderMap(
            key: ValueKey('map-$_id-${beforePickup || back}'),
            rider: riderAt, pickup: widget.pickup, drop: drop, toPickup: beforePickup || back,
            riderName: '${s?['rider_name'] ?? ''}'.trim(), fullScreen: true, controller: _map,
            bicycle: rider?['model'] == 'Bicycle', bottomPadding: height * sheetStart,
            onEta: (m) { if (mounted && m != _eta) setState(() => _eta = m); })
        : SyMap(
            center: riderAt ?? widget.pickup ?? drop ?? const LatLng(13.45, -16.68), zoom: 14,
            fitPoints: [if (riderAt != null) riderAt, if (widget.pickup != null) widget.pickup!, if (drop != null) drop],
            controller: _map, bottomPadding: height * sheetStart,
            markers: [
              if (widget.pickup != null) SyMarker(widget.pickup!, Icons.radio_button_checked, const Color(0xFFB45309), id: 'pickup'),
              if (drop != null) SyMarker(drop, Icons.place, const Color(0xFFB42318), id: 'drop'),
              if (riderAt != null) SyMarker(riderAt, rider?['model'] == 'Bicycle' ? Icons.pedal_bike : Icons.two_wheeler, const Color(0xFFF59E0B), id: 'rider', round: true),
            ]);

    // Small bubble at the top: where the rider is going and in how many minutes.
    final bubble = _eta != null && underway && !waitingHere && _arrivedAt == null
        ? '${beforePickup ? 'Pickup' : back ? 'Back to you' : _parcel['recipient_name'] ?? 'Drop-off'} · ${_eta!} min'
        : null;

    final name = '${rider?['name'] ?? s?['rider_name'] ?? ''}'.trim();
    final photo = '${rider?['photo_url'] ?? ''}'.trim();
    final phone = '${rider?['phone'] ?? ''}'.trim();
    final vehicle = [rider?['plate'], rider?['colour'], rider?['model']]
        .map((e) => '${e ?? ''}'.trim()).where((e) => e.isNotEmpty && e != 'null').join(' · ');

    final sheet = DraggableScrollableSheet(
      initialChildSize: sheetStart, minChildSize: 0.2, maxChildSize: 0.94, snap: true,
      snapSizes: const [sheetStart],
      builder: (context, scroll) => Material(
        elevation: 12,
        color: Theme.of(context).colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        child: ListView(controller: scroll, padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom), children: [
          Center(child: Container(width: 44, height: 5, margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(color: Colors.grey.shade400, borderRadius: BorderRadius.circular(3)))),
          // The essentials, like Bolt: one big line, the motorbike, the rider.
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_headline(), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800, height: 1.15)),
              if (vehicle.isNotEmpty && underway) Padding(padding: const EdgeInsets.only(top: 10),
                child: Text(vehicle, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
              if (name.isNotEmpty && underway) Padding(padding: const EdgeInsets.only(top: 2),
                child: Text(nameFor(name), style: TextStyle(fontSize: 16, color: Theme.of(context).colorScheme.onSurfaceVariant))),
              if (!underway && _detail != null) Padding(padding: const EdgeInsets.only(top: 4),
                child: Text(_reference, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))),
            ])),
            if (underway && name.isNotEmpty) CircleAvatar(
              radius: 34,
              backgroundColor: const Color(0xFFF59E0B),
              foregroundImage: photo.isEmpty || photo == 'null' ? null : NetworkImage(photo),
              child: Text(name.substring(0, 1).toUpperCase(),
                style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: Color(0xFF1B2A4A))),
            ),
          ]),
          // An online payment still to make: always in view, even with the panel down.
          PayNowBar(key: ValueKey('paybar-${widget.deliveryId}'), deliveryId: widget.deliveryId),
          if (_payBy case final text?) Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (DispatchServer.mapOrNull(s?['food']) case final f?) Padding(padding: const EdgeInsets.only(top: 12), child: FoodCard(food: f)),
          // A parcel that could not be delivered: the sender's decision comes first.
          for (final s in _stops) if (UndeliveredPanel.needed(s)) UndeliveredPanel(
            key: ValueKey('undelivered-${s['delivery_id']}'), stop: s, supportPhone: supportPhone,
            senderName: '${_pickup['name'] ?? ''}', senderIsMe: _pickup['is_me'] != false, onChanged: _load),
          if (underway) ...[
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: FilledButton.tonalIcon(
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => OnlineChatPage(
                  deliveryId: _id, title: 'Messages · $_reference'))),
                icon: const Icon(Icons.chat_bubble_outline), label: const Text('Message rider'))),
              if (phone.isNotEmpty && phone != 'null') ...[
                const SizedBox(width: 8),
                IconButton.filledTonal(tooltip: tr('Call $name'), icon: const Icon(Icons.call),
                  onPressed: () => launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(phone)))),
              ],
              const SizedBox(width: 8),
              IconButton.filledTonal(tooltip: tr('Share live tracking'), icon: const Icon(Icons.share), onPressed: _share),
            ]),
            if (Goods.of(_parcel) case final g? when !back) GoodsCustomerCard(goods: g, collected: !beforePickup,
              riderName: name, riderPhone: phone),
            CustomerArrivalCard(
              key: ValueKey('arrival-$_id-$beforePickup'),
              deliveryId: _id, reference: _reference, beforePickup: beforePickup,
              etaMinutes: beforePickup ? _eta : null, arrivedAt: _arrivedAt,
              personName: '${person[beforePickup ? 'name' : 'recipient_name'] ?? ''}',
              personPhone: phones is List && phones.isNotEmpty ? '${phones.first}' : '',
              personIsMe: person['is_me'] == true),
          ],
          if (_trip case final trip?) ...[
            const SizedBox(height: 18),
            Text(summary(trip, s?['payment_status'] == 'paid'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            StopsList(stops: _stops),
          ],
          for (final x in _stops) if (x['phase'] == 'returning' && x['can_try_again'] != true) Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('${x['recipient_name'] ?? 'The receiver'} could not be reached${x['retry_failed_at'] != null ? ' the second time' : ''}. '
                'The package is going back to $_backTo, free of charge.'
                '${((x['owes_gmd'] as num?) ?? 0) > 0 ? ' You owe ${gmd((x['owes_gmd'] as num?) ?? 0)}.' : ''}',
              style: const TextStyle(color: Color(0xFFB54708), fontWeight: FontWeight.w600))),
          if (_handoverInfo() case final info?) info,
          const Divider(height: 32),
          if (widget.details != null) widget.details!,
        ]),
      ),
    );

    return Stack(children: [
      Positioned.fill(child: map),
      Positioned(top: top + 10, left: 12, child: _roundButton(Icons.arrow_back, 'Back', () => Navigator.maybePop(context))),
      Positioned(top: top + 10, right: 12, child: Column(children: [
        _roundButton(Icons.shield_outlined, 'Help and safety', _help, label: 'Help'),
        const SizedBox(height: 10),
        if (riderAt != null) _roundButton(Icons.my_location, 'Show the rider', () => _map.move(riderAt, 16)),
      ])),
      // Between the back button and "Help".
      if (bubble != null) Positioned(top: top + 14, left: 68, right: 124, child: Center(child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(color: const Color(0xFF1B2A4A), borderRadius: BorderRadius.circular(12)),
        child: Text(bubble, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold)),
      ))),
      sheet,
    ]);
  }
}

/// Marks the full-screen delivery page, so the page's own status line and map are not shown twice.
class TrackingScope extends InheritedWidget {
  const TrackingScope({super.key, required super.child});
  static bool inside(BuildContext context) => context.dependOnInheritedWidgetOfExactType<TrackingScope>() != null;
  @override
  bool updateShouldNotify(TrackingScope oldWidget) => false;
}

/// SmileYobu support line (also in the Terms of Service).
String get supportPhone => ServiceHours.now.value.phone;
/// Public tracking page on the SmileYobu website.
const trackingPage = 'https://smileyobu.com/track.html';



/// Customer: where the rider is now, the road the rider takes, how far away,
/// and when they should arrive.
class LiveRiderMap extends StatefulWidget {
  const LiveRiderMap({super.key, required this.rider, this.pickup, this.drop, required this.toPickup, required this.riderName,
      this.fullScreen = false, this.bicycle = false, this.onEta, this.controller, this.bottomPadding = 0});
  final LatLng rider;
  final LatLng? pickup, drop;
  final bool toPickup;
  final String riderName;
  /// A bicycle needs about 4 minutes for 1 km.
  final bool bicycle;
  /// Whole-screen map (Bolt style): only the map, the time goes to [onEta].
  final bool fullScreen;
  final ValueChanged<int>? onEta;
  final SyMapController? controller;
  final double bottomPadding;

  @override
  State<LiveRiderMap> createState() => _LiveRiderMapState();
}

class _LiveRiderMapState extends State<LiveRiderMap> {
  /// Google road from where the rider was when routed to where they are going now,
  /// and pickup → destination. Kept for the whole app session, so reopening the
  /// screen does not ask Google again.
  static final Map<String, ({List<LatLng> points, double km, int minutes})> _cache = {};
  ({List<LatLng> points, double km, int minutes})? route;
  List<LatLng>? trip;
  DateTime? _lastAsked;
  bool _asking = false;
  int? _reported;

  LatLng? get target => widget.toPickup ? widget.pickup : widget.drop;
  String get _key => '${target?.latitude},${target?.longitude},${widget.toPickup}';

  @override
  void initState() {
    super.initState();
    final p = widget.pickup, d = widget.drop;
    if (p != null && d != null) {
      final k = 'trip:${p.latitude},${p.longitude}-${d.latitude},${d.longitude}';
      final cached = _cache[k];
      if (cached != null) {
        trip = cached.points;
      } else {
        _fetch([p, d]).then((r) {
          if (r != null) _cache[k] = r;
          if (mounted) setState(() => trip = r?.points);
        });
      }
    }
    route = _cache[_key];
    _route();
  }

  @override
  void didUpdateWidget(covariant LiveRiderMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.toPickup != widget.toPickup) route = _cache[_key];
    _route();
  }

  /// Google first (same roads as the price); the free OSRM server only as a fallback.
  static Future<({List<LatLng> points, double km, int minutes})?> _fetch(List<LatLng> stops,
      {bool traffic = false}) async {
    final g = await GoogleMapsService.route(stops, traffic: traffic);
    if (g != null && g.points.length > 1) return (points: g.points, km: g.km, minutes: g.minutes);
    final points = await RoutingService.routeThrough(stops);
    if (points == null || points.length < 2) return null;
    final km = _length(points);
    return (points: points, km: km, minutes: (km / 25 * 60).round());
  }

  static double _length(List<LatLng> pts) {
    var km = 0.0;
    for (var i = 1; i < pts.length; i++) {
      km += RoutePlanner.straightKm(pts[i - 1], pts[i]);
    }
    return km;
  }

  /// Index of the route point nearest the rider, and how far the rider is from it.
  (int, double) _nearest(List<LatLng> pts) {
    var best = 0;
    var bestKm = double.infinity;
    for (var i = 0; i < pts.length; i++) {
      final d = RoutePlanner.straightKm(pts[i], widget.rider);
      if (d < bestKm) { bestKm = d; best = i; }
    }
    return (best, bestKm);
  }

  /// Asks Google for the road only when there is none yet, or the rider has left it
  /// (more than ~200 m away), at most once a minute: about 2–4 requests per delivery.
  void _route() {
    final t = target;
    if (t == null || _asking) return;
    final r = route;
    if (r != null && _nearest(r.points).$2 <= 0.2) return;
    final last = _lastAsked;
    if (r != null && last != null && DateTime.now().difference(last) < const Duration(minutes: 1)) return;
    _asking = true;
    _lastAsked = DateTime.now();
    final key = _key;
    // The rider's road now: with today's traffic, so Google picks the fastest way.
    _fetch([widget.rider, t], traffic: true).then((fresh) {
      _asking = false;
      if (fresh == null) return;
      _cache[key] = fresh;
      if (mounted && key == _key) setState(() => route = fresh);
    });
  }

  static Widget _legend(Widget icon, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
    icon, const SizedBox(width: 4), Text(label, style: const TextStyle(fontSize: 12)),
  ]);

  @override
  Widget build(BuildContext context) {
    final rider = widget.rider, pickup = widget.pickup, drop = widget.drop, t = target;
    final points = [rider, if (pickup != null) pickup, if (drop != null) drop];
    String? eta;
    int? etaMinutes;
    // The part of the road still ahead of the rider (drawn on the phone, no extra Google request).
    List<LatLng>? road;
    final r = route;
    if (r != null) {
      final (idx, _) = _nearest(r.points);
      road = [rider, ...r.points.skip(idx + 1)];
    }
    if (t != null) {
      double km;
      int minutes;
      if (r != null && road != null && r.km > 0) {
        km = _length(road);
        minutes = widget.bicycle ? (km * 4).round() : (r.minutes * (km / r.km)).round();
      } else {
        minutes = RoutePlanner.travelMinutes(rider, t).round();
        km = RoutePlanner.roadKm(rider, t);
      }
      etaMinutes = minutes < 1 ? 1 : minutes;
      final at = DateTime.now().add(Duration(minutes: minutes));
      String two(int n) => n.toString().padLeft(2, '0');
      eta = '${widget.riderName.isEmpty ? 'Your rider' : widget.riderName} is about ${minutes < 1 ? 1 : minutes} min '
          '(${km.toStringAsFixed(1)} km) from the ${widget.toPickup ? 'pickup' : 'destination'} · '
          'expected around ${two(at.hour)}:${two(at.minute)}';
    }
    final whole = trip;
    final lines = [
      // The whole trip, pickup → destination, in light blue while going to the pickup.
      if (whole != null && widget.toPickup) SyLine(whole, color: const Color(0x991656A0), width: 4),
      // The road the rider takes now.
      if (road != null) SyLine(road, width: widget.fullScreen ? 7 : 5)
      else if (t != null) SyLine([rider, t], width: 3, dotted: true),
    ];
    final markers = [
      if (pickup != null) SyMarker(pickup, Icons.radio_button_checked, const Color(0xFFB45309), id: 'pickup'),
      if (drop != null) SyMarker(drop, Icons.place, const Color(0xFFB42318), id: 'drop'),
      SyMarker(rider, widget.bicycle ? Icons.pedal_bike : Icons.two_wheeler, const Color(0xFFF59E0B), id: 'rider', round: true),
    ];
    if (widget.fullScreen) {
      final m = etaMinutes;
      if (m != null && m != _reported) {
        _reported = m;
        WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) widget.onEta?.call(m); });
      }
      return SyMap(center: rider, zoom: 15, fitPoints: points, lines: lines, markers: markers,
        controller: widget.controller, bottomPadding: widget.bottomPadding);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (eta != null) Text(eta, style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(height: 220, child: SyMap(
          center: rider,
          zoom: 14,
          fitPoints: points,
          lines: [
            // The whole trip, pickup → destination, in light blue while going to the pickup.
            if (whole != null && widget.toPickup) SyLine(whole, color: const Color(0x991656A0), width: 4),
            // The road the rider takes now.
            if (road != null) SyLine(road)
            else if (t != null) SyLine([rider, t], width: 3, dotted: true),
          ],
          markers: [
            if (pickup != null) SyMarker(pickup, Icons.radio_button_checked, const Color(0xFFB45309), id: 'pickup'),
            if (drop != null) SyMarker(drop, Icons.place, const Color(0xFFB42318), id: 'drop'),
            SyMarker(rider, widget.bicycle ? Icons.pedal_bike : Icons.two_wheeler, const Color(0xFFF59E0B), id: 'rider', round: true),
          ],
        )),
      ),
      const SizedBox(height: 4),
      Wrap(spacing: 14, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
        _legend(const Icon(Icons.two_wheeler, size: 16, color: Color(0xFF1B2A4A)), 'Rider (now)'),
        _legend(const Icon(Icons.radio_button_checked, size: 16, color: Color(0xFFB45309)), 'Pickup'),
        _legend(const Icon(Icons.place, size: 16, color: Color(0xFFB42318)), 'Destination'),
        const InfoButton('Arrival time is an estimate; the map updates every 10 seconds.', title: 'Arrival time'),
      ]),
    ]);
  }
}
