import 'dart:async';
import 'dart:io';

import 'phone_box.dart';
import 'i18n/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException, StorageException;
import 'package:url_launcher/url_launcher.dart';

import 'english_name.dart';
import 'finance_service.dart' show PaymentRules;
import 'finance_widgets.dart' show gmd;
import 'goods_payment.dart';
import 'arrival_panels.dart';
import 'location_services.dart' show RoutingService;
import 'map_picker.dart';
import 'pricing.dart';
import 'reverse_geocoding_service.dart';
import 'online_chat_page.dart';
import 'photo_capture.dart';
import 'reading_help.dart';
import 'rider_hub.dart' show OfferRouteMap;
import 'rider_live_map.dart';
import 'rider_trip.dart';
import 'sy_map.dart' show SyMapController;
import 'supabase/dispatch_server.dart';
import 'food_order_page.dart' show FoodCard;

/// The stages of a real (server) delivery, in order.
class RiderStages {
  static const order = <String>['assigned', 'heading_to_pickup', 'collected', 'on_the_way', 'delivered'];
  static const labels = <String>['Accepted', 'Heading to pickup', 'Package collected', 'On the way', 'Delivered'];

  /// "Not available" and "Returned" happen at the drop-off.
  static int index(String status) =>
      status == 'not_available' || status == 'returned' ? order.indexOf('on_the_way') : order.indexOf(status);

  static String label(String status) => switch (status) {
    'assigned' => 'Accepted · go to the pickup',
    'heading_to_pickup' => 'Heading to the pickup',
    'collected' => 'Package collected',
    'on_the_way' => 'On the way to the receiver',
    'delivered' => 'Delivered',
    'not_available' => 'Receiver not available',
    'returned' => 'Returned to the sender',
    'cancelled' => 'Cancelled',
    _ => status,
  };

  /// The next stage and the button that moves there.
  static (String, String)? next(String status) => switch (status) {
    'assigned' => ('heading_to_pickup', 'Start: heading to pickup'),
    'heading_to_pickup' => ('collected', 'Package collected'),
    'collected' => ('on_the_way', 'Start delivery to receiver'),
    'on_the_way' => ('delivered', 'Package delivered'),
    _ => null,
  };
}

String riderTime(Object? iso) {
  final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (t == null) return '';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}';
}

String riderDate(Object? iso) {
  final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (t == null) return '';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.day)}/${two(t.month)} ${two(t.hour)}:${two(t.minute)}';
}

/// A delivery the rider accepted: stage, people, payment and the next step.
/// Used on the rider's Home (compact) and on the delivery page (full).
class RiderDeliveryFlow extends StatefulWidget {
  const RiderDeliveryFlow({super.key, required this.data, this.onChanged, this.onOpen, this.compact = false,
      this.sheet = false});
  final Map<String, dynamic> data;
  /// Inside the slide-up panel over the full-screen map: the essentials first, the rest below.
  final bool sheet;

  /// Called with the updated delivery after an action.
  final ValueChanged<Map<String, dynamic>>? onChanged;

  /// Opens the full delivery page (Home card only).
  final VoidCallback? onOpen;
  final bool compact;

  @override
  State<RiderDeliveryFlow> createState() => _RiderDeliveryFlowState();
}

class _RiderDeliveryFlowState extends State<RiderDeliveryFlow> {
  bool busy = false;

  Map<String, dynamic> get r => widget.data;
  String get status => '${r['status'] ?? ''}';
  bool get mine => '${r['offer_status'] ?? 'accepted'}' == 'accepted';
  bool get paid => '${r['payment_status'] ?? ''}' == 'paid';
  bool get cash => '${r['payment_method'] ?? ''}' == 'Cash';
  String get timing => '${r['payment_timing'] ?? ''}';
  /// Several drop-offs: the customer pays once for the whole trip.
  RiderTrip? get trip => RiderTrip.of(r);
  num get fee => trip?.total ?? (r['fee_gmd'] as num?) ?? 0;
  String get _forTrip => trip == null ? '' : ' for the whole trip';
  /// Cash still to collect (after a price increase: only the balance).
  num get toCollect => trip != null ? (paid ? 0 : fee) : (r['balance_gmd'] as num?) ?? fee;
  String get fareStatus => '${r['fare_status'] ?? ''}';

  /// Everything about this parcel: second try, return, the sender's answer.
  Map<String, dynamic> get parcel => DispatchServer.mapOrNull(r['parcel']) ?? const {};
  String get phase => '${parcel['phase'] ?? ''}';
  Map<String, dynamic> get calls => DispatchServer.mapOrNull(r['calls']) ?? const {};
  bool get secondTry => parcel['second_try'] == true && status == 'on_the_way';
  num get extra => (parcel['retry_fee_gmd'] as num?) ?? 0;
  /// Cash for the second try that the recipient still has to pay.
  bool get extraDue => secondTry && parcel['retry_method'] == 'cash' && parcel['retry_paid'] != true;
  bool get absent => status == 'not_available';
  bool get returning => absent && phase == 'returning';

  /// Arrival times reported by the "I have arrived" panel.
  DateTime? _arrivedPickup, _arrivedDrop;

  /// The rider has tapped "I have arrived" where the current step happens.
  bool get arrivedHere => status == 'heading_to_pickup' ? _arrivedPickup != null
      : status == 'on_the_way' ? _arrivedDrop != null : true;

  void _arrival(bool pickup, DateTime? at) {
    if ((pickup ? _arrivedPickup : _arrivedDrop) == at || !mounted) return;
    setState(() { if (pickup) { _arrivedPickup = at; } else { _arrivedDrop = at; } });
  }

  /// Cash can be taken now: at the pickup, or at the destination – after arriving there.
  bool get cashDueNow => arrivedHere && cash && !paid && mine && !returning &&
      ((timing == 'Pay at pickup' && status == 'heading_to_pickup') ||
       (timing == 'Pay at delivery' && status == 'on_the_way') ||
       // Balance after a price increase: collected at the drop-off.
       (((r['paid_so_far_gmd'] as num?) ?? 0) > 0 && status == 'on_the_way'));

  /// Why the next step cannot be taken yet, if it cannot.
  String? get blocked {
    final next = RiderStages.next(status)?.$1;
    final needsPayment = (next == 'collected' && (timing == 'Pay now' || timing == 'Pay at pickup')) ||
        next == 'delivered';
    if (!needsPayment || paid) return null;
    if (cash) {
      return next == 'collected'
          ? 'Collect ${gmd(fee)} cash and confirm it before taking the package.'
          : 'Collect ${gmd(fee)} cash and confirm it before handing over the package.';
    }
    return next == 'collected'
        ? 'Waiting for the payment. Do not collect the package until it shows as paid.'
        : 'Waiting for the payment. Do not hand over the package until it shows as paid.';
  }

  @override
  void initState() {
    super.initState();
    _measureReturn();
  }

  @override
  void didUpdateWidget(covariant RiderDeliveryFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Going to the same place a second time: arrive again.
    if (parcel['arrived_at'] == null && _arrivedDrop != null && status == 'on_the_way'
        && oldWidget.data['status'] != 'on_the_way') {
      _arrivedDrop = null;
    }
    _measureReturn();
  }

  /// Once per return: the road distance back to the sender, so SmileYobu pays the right amount.
  static final Set<String> _measured = {};
  Future<void> _measureReturn() async {
    final from = _point(r['return_from_lat'], r['return_from_lng']), to = _point(r['pickup_lat'], r['pickup_lng']);
    final key = '${r['delivery_id']}|${r['return_started_at']}';
    if (!returning || !mine || r['return_km_measured'] == true || from == null || to == null || !_measured.add(key)) return;
    try {
      final km = await RoutingService.roadDistanceKm(from, to);
      final answer = await DispatchServer.returnKm('${r['delivery_id']}', km);
      final updated = DispatchServer.mapOrNull(answer['delivery']);
      if (updated != null && mounted) widget.onChanged?.call(updated);
    } catch (_) {/* the server keeps its own estimate */}
  }

  void _snack(String message) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run(Future<Map<String, dynamic>> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final answer = await action();
      final updated = DispatchServer.mapOrNull(answer['delivery']);
      if (updated != null) widget.onChanged?.call(updated);
      _snack('${answer['message'] ?? ''}');
    } catch (e) {
      _snack(DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _advance() async {
    final next = RiderStages.next(status);
    if (next == null) return;
    if (next.$1 == 'delivered') return _handover(returned: false);
    var tries = 0;
    await _run(() => DispatchServer.patiently(() async {
      tries++;
      final answer = await DispatchServer.riderAdvance('${r['delivery_id']}', next.$1);
      // The first try was saved and only its answer got lost: nothing to complain about.
      final now = DispatchServer.mapOrNull(answer['delivery']);
      return tries > 1 && '${now?['status']}' == next.$1 ? {...answer, 'message': ''} : answer;
    }));
  }

  /// Hand over (or return) with the required proof-of-delivery photo.
  /// The proof photo when it could not be saved yet: the rider does not have to take it again.
  _HandoverResult? _unsaved;
  String? _uploaded;

  Goods? get goods => Goods.of(parcel);
  bool get _hasParcel => status == 'collected' || status == 'on_the_way' || status == 'not_available';

  Future<void> _handover({required bool returned}) async {
    // The rider paid the shop: first his own money, then the parcel.
    final g = goods;
    if (!returned && _unsaved == null && g != null && !g.sendFirst && !await GoodsRiderBox.askPaidBack(context, g)) return;
    if (!mounted) return;
    // A full page (not a pop-up), so the photo preview always has room to show.
    final result = _unsaved ?? await Navigator.push<_HandoverResult>(context, MaterialPageRoute(fullscreenDialog: true,
      builder: (_) => _HandoverDialog(recipient: '${r['recipient_name'] ?? 'the receiver'}', returned: returned)));
    if (result == null || !mounted) return;
    _unsaved = result;
    await _run(() => _saveHandover('${r['delivery_id']}', result, returned));
  }

  /// Up to three tries, because the server or the network can be slow for a moment.
  Future<Map<String, dynamic>> _saveHandover(String id, _HandoverResult result, bool returned) async {
    for (var attempt = 1; ; attempt++) {
      try {
        final path = _uploaded ??= await DispatchServer.uploadDeliveryPhoto(id, result.photo, returned ? 'returned' : 'proof');
        final answer = returned ? await DispatchServer.handedBack(id, path) : await DispatchServer.complete(id, path, result.handover);
        _unsaved = null;
        _uploaded = null;
        return answer;
      } catch (e) {
        // It may be saved already, and only the answer got lost.
        if (!returned) {
          try {
            final now = await DispatchServer.riderDelivery(id, now: true);
            if ('${now['status']}' == 'delivered') {
              _unsaved = null;
              _uploaded = null;
              return {'message': 'Delivered. Well done!', 'delivery': now};
            }
          } catch (_) {}
        }
        // Our server says what is missing (for example a name): open the page again.
        if (e is PostgrestException && e.code == 'P0001') {
          _unsaved = null;
          _uploaded = null;
          rethrow;
        }
        // The photo is no longer on the phone: only a new one helps.
        if (_uploaded == null && !await File(result.photo).exists()) {
          _unsaved = null;
          throw StateError('The photo is no longer on this phone. Please take it again.');
        }
        if (attempt == 3) {
          throw StateError(DispatchServer.mayRetry(e) ? 'Not saved yet. Your photo is kept – please tap the button again.'
              : 'Not saved yet. Your photo is kept – please tap the button again. Code: ${DispatchServer.problemCode(e)}');
        }
        // The sign-in may have run out while the camera was open.
        if (e is StorageException) await DispatchServer.renewSignIn();
        await Future<void>.delayed(Duration(seconds: 2 * attempt));
      }
    }
  }

  Future<void> _recipientAbsent() async {
    final more = trip != null && trip!.stops.any((s) => s['status'] == 'collected');
    final name = '${r['recipient_name'] ?? 'the receiver'}';
    final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: Text('$name not available?'),
      content: Text('You keep this package. '
          '${secondTry ? 'This was the second try, so take it back to the sender.'
              : more ? 'Your next drop-off opens now. After the last drop-off the sender decides what to do with this package.'
              : 'Take it back to the sender. The sender can still ask you to try again.'}\n\n'
          'If the receiver or the sender asked you by phone to give it to someone else who is here, '
          'tap "Go back" and use the green button instead.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Go back')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Not available')),
      ],
    ));
    if (yes == true) await _run(() => DispatchServer.notAvailable('${r['delivery_id']}'));
  }

  /// Second try: the recipient does not pay the cash, so the parcel is not handed over.
  Future<void> _extraNotPaid() async {
    final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: Text('${gmd(extra)} not paid?'),
      content: const Text('Do not hand over the package. Take it back to the sender.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Go back')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Not paid – return it')),
      ],
    ));
    if (yes == true) await _run(() => DispatchServer.notAvailable('${r['delivery_id']}', reason: 'not_paid'));
  }

  Future<void> _extraPaid() async {
    final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: const Text('Cash received?'),
      content: Text('Confirm only when ${gmd(extra)} is in your hand. All cash is handed in to SmileYobu.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Not yet')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text('Yes, ${gmd(extra)} received')),
      ],
    ));
    if (yes == true) await _run(() => DispatchServer.confirmExtra('${r['delivery_id']}'));
  }

  /// Second try paid in cash by the recipient: first the money, then the parcel.
  Widget _extraCash() => Container(
    margin: const EdgeInsets.only(top: 10),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(10)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('CASH FOR THE SECOND TRY', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF806000))),
      Text(gmd(extra), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: Color(0xFF806000))),
      const Text('Collect it before you hand over the package.', style: TextStyle(color: Color(0xFF806000))),
      const SizedBox(height: 10),
      SizedBox(height: 46, child: FilledButton.icon(
        style: FilledButton.styleFrom(backgroundColor: const Color(0xFF806000), foregroundColor: Colors.white),
        onPressed: busy ? null : _extraPaid,
        icon: const Icon(Icons.payments_outlined),
        label: Text('Confirm ${gmd(extra)} cash received', style: const TextStyle(fontWeight: FontWeight.bold)),
      )),
      const SizedBox(height: 6),
      TextButton(onPressed: busy ? null : _extraNotPaid, child: const Text('Not paid – return the package')),
    ]),
  );

  /// The booked pickup or drop-off is wrong (or another place was asked for): pick the right place,
  /// the server works out the price.
  Future<void> _changeAddress({required bool pickup}) async {
    final from = _point(r['pickup_lat'], r['pickup_lng']);
    final to = _point(r['destination_lat'], r['destination_lng']);
    final point = await Navigator.push<LatLng>(context,
        MaterialPageRoute(builder: (_) => MapPicker(initial: pickup ? from : to)));
    if (point == null || from == null || to == null || !mounted) return;
    // Several drop-offs: at most 1 km, measured from the stop before; the price stays the same.
    final t = trip;
    final metres = const Distance().as(LengthUnit.Meter, pickup ? from : to, point);
    if (t != null && metres > 1000) {
      return _snack('With several drop-offs a place can only move up to 1 km. Use the booked place, '
          'or ask Dispatch to book the new place separately.');
    }
    var start = from;
    if (t != null && !pickup) {
      for (final s in t.stops) {
        if (s['stop'] == t.stop - 1) start = RiderTrip.point(s) ?? start;
      }
    }
    setState(() => busy = true);
    double? km;
    String? label;
    try {
      await Pricing.refresh();
      km = pickup ? await RoutingService.roadDistanceKm(point, to) : await RoutingService.roadDistanceKm(start, point);
      label = await ReverseGeocodingService.describe(point);
    } catch (_) {}
    if (!mounted) return;
    setState(() => busy = false);
    if (km == null) return _snack('The road distance could not be found. Check your connection and try again.');
    final price = Pricing.fare(km);
    final moved = const Distance().as(LengthUnit.Meter, pickup ? from : to, point) / 1000;
    final where = pickup ? 'pickup' : 'drop-off';
    var reason = 'wrong_address';
    final yes = await showDialog<bool>(context: context, builder: (dialog) => StatefulBuilder(
      builder: (dialog, update) => AlertDialog(
        title: Text('Change $where address'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('The right place is about ${moved.toStringAsFixed(1)} km from the booked $where'
              '${label == null ? '' : ' ($label)'}.'),
          const SizedBox(height: 8),
          Text(t != null ? 'The price of the trip stays the same.'
              : 'Delivery distance now ${km!.toStringAsFixed(1)} km → price ${gmd(price)} (booked: ${gmd(fee)}).',
            style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          const Text('Why?'),
          RadioGroup<String>(
            groupValue: reason,
            onChanged: (v) => update(() => reason = v ?? reason),
            child: Column(children: [
              const RadioListTile<String>(contentPadding: EdgeInsets.zero, value: 'wrong_address',
                title: Text('The booked address or pin was wrong')),
              RadioListTile<String>(contentPadding: EdgeInsets.zero, value: pickup ? 'sender_request' : 'recipient_request',
                title: Text(pickup ? 'The sender asked for another place' : 'The receiver asked for another place')),
            ]),
          ),
          const SizedBox(height: 4),
          if (t == null) const Text('A higher price must first be approved by the customer – wait for the answer before going there.'),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Send')),
        ],
      ),
    ));
    if (yes == true) {
      await _run(() => DispatchServer.riderChangeAddress('${r['delivery_id']}', pickup ? 'pickup' : 'drop',
          point.latitude, point.longitude, km!, label ?? '', reason: reason));
    }
  }

  /// Price change waiting for the customer, or declined.
  Widget _fareCard() {
    if (fareStatus == 'awaiting_customer') {
      return Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(10)),
        child: Text('Waiting for the customer to approve the new price ${gmd((r['fare_new_fee'] as num?) ?? 0)}. '
            'Do not go to the new place yet.',
          style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF2B2100))),
      );
    }
    if (fareStatus == 'declined') {
      return Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFFFE8D6), borderRadius: BorderRadius.circular(10)),
        child: Text('The customer declined the new price. Use the booked ${r['fare_kind'] == 'pickup' ? 'pickup' : 'drop-off'} at ${gmd(fee)}.',
          style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF7A2E0E))),
      );
    }
    return const SizedBox.shrink();
  }

  static List<String> _phones(Object? raw) =>
      raw is List ? raw.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList() : <String>[];

  /// Right under the "delivered" button once the rider has arrived: call both people, then "not available".
  Widget _absentButton() {
    if (status != 'on_the_way' || !mine || !arrivedHere) return const SizedBox.shrink();
    final toRecipient = _phones(r['recipient_phones']), toSender = _phones(r['sender_phones']);
    final same = calls['same_person'] == true;
    final ready = calls['ready'] == true;
    Widget call(String who, String label, List<String> phones) => Expanded(child: OutlinedButton.icon(
      onPressed: () => _callPerson(who, phones.first),
      icon: Icon(calls[who] == true ? Icons.check_circle : Icons.call, size: 20,
        color: calls[who] == true ? const Color(0xFF187344) : null),
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    ));
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(ready ? 'Nobody there?' : same ? 'Nobody there? Call first.' : 'Nobody there? Call both first.',
          style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Row(children: [
          if (toRecipient.isNotEmpty) call('recipient', 'Receiver', toRecipient),
          if (toRecipient.isNotEmpty && toSender.isNotEmpty && !same) const SizedBox(width: 8),
          if (toSender.isNotEmpty && !same) call('sender', 'Sender', toSender),
        ]),
        const SizedBox(height: 8),
        SizedBox(height: 46, child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xFFB42318),
            side: BorderSide(color: ready ? const Color(0xFFB42318) : Colors.grey.shade400)),
          onPressed: busy || !ready ? null : _recipientAbsent,
          icon: const Icon(Icons.person_off_outlined),
          label: const Text('Receiver not available', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        )),
      ]),
    );
  }

  /// "Not available": waiting for the sender's answer, or taking the parcel back.
  Widget _absentCard() {
    const brown = Color(0xFF7A2E0E);
    final sender = '${r['sender_name'] ?? 'the sender'}';
    final owes = (parcel['owes_gmd'] as num?) ?? 0;
    if (phase == 'handed_back') return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFFFFE4D0), borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(returning ? 'RETURNING TO THE SENDER' : 'RECEIVER NOT AVAILABLE',
          style: const TextStyle(fontWeight: FontWeight.bold, color: brown)),
        if (returning) ...[
          Text('Take the package back to $sender at the pickup. SmileYobu pays you for this ride.', style: const TextStyle(color: brown)),
          if (owes > 0) Text('$sender still owes SmileYobu ${gmd(owes)}. Do not collect it; Dispatch does.',
            style: const TextStyle(color: brown, fontWeight: FontWeight.w600)),
        ] else _AnswerClock(key: ValueKey('answer-${r['delivery_id']}-${parcel['decide_until']}'),
            seconds: (parcel['seconds_left'] as num?)?.toInt(),
            paying: parcel['retry_method'] == 'online', sender: sender, extra: extra),
      ]),
    );
  }

  Future<void> _confirmCash() async {
    final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: const Text('Cash received?'),
      content: Text('Confirm only when ${gmd(toCollect)} is in your hand. All cash is handed in to SmileYobu.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Not yet')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text('Yes, ${gmd(toCollect)} received')),
      ],
    ));
    if (yes == true) await _run(() => DispatchServer.patiently(() => DispatchServer.riderConfirmCash('${r['delivery_id']}')));
  }

  /// At the drop-off the calls are noted: "Recipient not available" opens after them.
  Future<void> _callPerson(String who, String phone) async {
    if (status == 'on_the_way' && arrivedHere && mine) {
      DispatchServer.callLogged('${r['delivery_id']}', who).then((answer) {
        final updated = DispatchServer.mapOrNull(answer['delivery']);
        if (updated != null && mounted) widget.onChanged?.call(updated);
      }).catchError((Object e) { _snack(DispatchServer.friendly(e)); });
    }
    await _call(phone);
  }

  Future<void> _call(String phone) async {
    final ok = await launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(phone)));
    if (!ok) _snack('Could not open the phone app.');
  }

  /// SMS (or WhatsApp) with a polite first sentence, for a person who may not have the app.
  Future<void> _sms(String who, String phone) async {
    final name = '${r['rider_name'] ?? ''}'.trim();
    final text = 'Hello, I am ${name.isEmpty ? 'your SmileYobu rider' : '$name, your SmileYobu rider'}. '
        '${status == 'on_the_way' && who == 'recipient' ? 'I am on the way with your package.' : who == 'sender' && (status == 'assigned' || status == 'heading_to_pickup') ? 'I am coming to collect the package.' : 'It is about the package ${r['reference'] ?? ''}.'}';
    final ok = await launchUrl(Uri.parse('sms:${PhoneRule.dial(phone)}?body=${Uri.encodeComponent(text)}'));
    if (!ok) _snack('Could not open the messages app.');
  }

  /// Who made the booking ('sender', 'recipient' or 'other'): only this person reads the chat in the app.
  String get _bookedBy => '${r['booked_by'] ?? ''}';

  /// The message button of a person: in the app when this person booked, otherwise SMS.
  /// At the drop-off card ([ask]) the rider chooses, because two people wait for news.
  Future<void> _writeTo(String who, String? phone, {bool ask = false}) async {
    if (_bookedBy == who) return _openChat();
    if (!ask && _bookedBy.isNotEmpty && phone != null) return _sms(who, phone);
    if (phone == null) return _openChat();
    final booker = '${r['customer_name'] ?? ''}'.trim();
    final choice = await showModalBottomSheet<String>(context: context, showDragHandle: true, builder: (sheet) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text('Who do you want to write to?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
        ListTile(leading: const Icon(Icons.chat_bubble_outline),
          title: booker.isEmpty ? const Text('Customer') : Text('Customer · ${nameFor(booker)}'),
          subtitle: const Text('Message in the app'), onTap: () => Navigator.pop(sheet, 'chat')),
        ListTile(leading: const Icon(Icons.sms_outlined),
          title: Text(who == 'sender' ? 'Sender: ${nameFor(r['sender_name'])}' : 'Receiver: ${nameFor(r['recipient_name'])}'),
          subtitle: const Text('SMS or WhatsApp'), onTap: () => Navigator.pop(sheet, 'sms')),
        const SizedBox(height: 8),
      ])));
    if (!mounted || choice == null) return;
    if (choice == 'chat') {
      _openChat();
    } else {
      await _sms(who, phone);
    }
  }

  void _openChat() => Navigator.push(context, MaterialPageRoute(builder: (_) => OnlineChatPage(
    deliveryId: '${r['delivery_id']}', title: 'Messages · ${r['reference'] ?? ''}')));

  static LatLng? _point(Object? lat, Object? lng) =>
      lat is num && lng is num ? LatLng(lat.toDouble(), lng.toDouble()) : null;

  Widget _person(IconData icon, String place, String? landmarks, String who, Object? phones, String callAs) {
    final list = phones is List ? phones.map((e) => '$e').where((e) => e.trim().isNotEmpty).toList() : <String>[];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 22),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(place, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (landmarks != null && landmarks.trim().isNotEmpty && landmarks != 'null') ...[
            Text('Note: $landmarks', style: Theme.of(context).textTheme.bodySmall),
            TranslateLink(landmarks),
          ],
          Text(who),
        ])),
        if (list.isNotEmpty && mine) ...[
          IconButton.filledTonal(
            tooltip: tr(_bookedBy == callAs ? 'Message in the app' : 'Text message (SMS) to ${list.first}'),
            icon: Icon(_bookedBy == callAs ? Icons.chat_bubble_outline : Icons.sms_outlined),
            onPressed: () => _writeTo(callAs, list.first),
          ),
          IconButton.filledTonal(
            tooltip: tr('Call ${list.first}'),
            icon: const Icon(Icons.call),
            onPressed: () => _callPerson(callAs, list.first),
          ),
        ],
      ]),
    );
  }

  /// The stages as a vertical line with ticks (not buttons), like the customer's view.
  Widget _steps() {
    const green = Color(0xFF187344);
    final scheme = Theme.of(context).colorScheme;
    final at = RiderStages.index(status);
    final times = [r['accepted_at'], r['heading_at'], r['collected_at'], r['delivery_started_at'], r['delivered_at']];
    final count = RiderStages.labels.length;
    return Column(children: [
      for (var i = 0; i < count; i++) Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Column(children: [
          Icon(i <= at ? Icons.check_circle : i == at + 1 ? Icons.radio_button_checked : Icons.circle_outlined,
            size: 22, color: i <= at ? green : i == at + 1 ? const Color(0xFFF59E0B) : scheme.outlineVariant),
          if (i < count - 1) Container(width: 2, height: 18, color: i < at ? green : scheme.outlineVariant),
        ]),
        const SizedBox(width: 10),
        Expanded(child: Padding(padding: const EdgeInsets.only(top: 1), child: Text(RiderStages.labels[i],
          style: TextStyle(fontWeight: i == at + 1 ? FontWeight.bold : FontWeight.normal,
            color: i <= at || i == at + 1 ? null : scheme.onSurfaceVariant)))),
        if (i <= at) Text(riderTime(times[i]), style: Theme.of(context).textTheme.bodySmall),
      ]),
    ]);
  }

  String _paidAt() {
    final t = DateTime.tryParse('${r['paid_at'] ?? ''}')?.toLocal();
    return t == null ? '' : ' · ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  Widget _payment() {
    if (paid) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFDDF3E4), borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          const Icon(Icons.check_circle, color: Color(0xFF187344)),
          const SizedBox(width: 8),
          Expanded(child: Text(r['paid_via'] == 'cash'
              ? 'Cash received$_forTrip · ${gmd(fee)}${_paidAt()}'
              : 'PAID$_forTrip · ${gmd(fee)}${r['paid_via'] == null ? '' : ' by ${r['payment_method'] ?? 'mobile money'}'}${_paidAt()}',
            style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF0B4D22)))),
        ]),
      );
    }
    if (cash) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(10)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(((r['paid_so_far_gmd'] as num?) ?? 0) > 0 ? 'BALANCE TO COLLECT' : 'CASH TO COLLECT',
            style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF806000))),
          Text(gmd(toCollect), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: Color(0xFF806000))),
          Text(cashDueNow ? '${PaymentRules.label(timing)} · collect it now'
              : (!arrivedHere && ((timing == 'Pay at pickup' && status == 'heading_to_pickup') ||
                   (timing == 'Pay at delivery' && status == 'on_the_way')))
                  ? '${PaymentRules.label(timing)} · tap "I have arrived" first, then collect it' : '${PaymentRules.label(timing)} · collect it ${timing == 'Pay at delivery' ? 'from the receiver' : 'at the pickup'}',
            style: const TextStyle(color: Color(0xFF806000))),
          if (cashDueNow) ...[
            const SizedBox(height: 10),
            SizedBox(height: 44, child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF806000), foregroundColor: Colors.white),
              onPressed: busy ? null : _confirmCash,
              icon: const Icon(Icons.payments_outlined),
              label: Text('Confirm ${gmd(toCollect)} cash received', style: const TextStyle(fontWeight: FontWeight.bold)),
            )),
          ],
        ]),
      );
    }
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFFFFE8D6), borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${r['payment_method'] ?? 'Electronic'} · ${gmd(toCollect)}',
          style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF7A2E0E))),
        const Text('Waiting for payment confirmation. Nothing to collect from the customer.',
          style: TextStyle(color: Color(0xFF7A2E0E))),
      ]),
    );
  }

  String _nextLabel((String, String) next) => trip == null ? next.$2 : switch (next.$1) {
    'collected' => 'All ${trip!.count} packages collected',
    'on_the_way' => 'Start: go to drop-off ${trip!.stop}',
    'delivered' => 'Drop-off ${trip!.stop} delivered',
    _ => next.$2,
  };

  /// Where the rider goes now: the pickup before collection (or when returning the parcel), else the drop-off.
  bool get toPickup => status == 'assigned' || status == 'heading_to_pickup' || returning;

  /// The slide-up panel: what the rider needs right now at the top (where, who, cash, the next
  /// button); slide up for the steps, notes, both people, parcel, earnings and the other options.
  Widget _sheetView(LatLng? pickup, LatLng? drop, (String, String)? next, String? reason) {
    final scheme = Theme.of(context).colorScheme;
    final atPickup = toPickup;
    final place = '${atPickup ? r['pickup_label'] : r['destination_label']}';
    final landmarks = '${(atPickup ? r['pickup_landmarks'] : r['destination_landmarks']) ?? ''}';
    final who = nameFor(atPickup ? r['sender_name'] : r['recipient_name']);
    final phonesRaw = atPickup ? r['sender_phones'] : r['recipient_phones'];
    final phones = phonesRaw is List ? phonesRaw.map((e) => '$e').where((e) => e.trim().isNotEmpty).toList() : <String>[];
    final headline = switch (status) {
      'assigned' || 'heading_to_pickup' => 'Go to the pickup',
      'collected' => trip == null ? 'Package collected – start the delivery' : 'Next: drop-off ${trip!.stop} of ${trip!.count}',
      'on_the_way' => secondTry ? 'Second try: go to ${r['recipient_name'] ?? 'the receiver'}'
          : arrivedHere ? 'Hand over the package'
          : (trip == null ? 'Go to the drop-off' : 'Go to drop-off ${trip!.stop} of ${trip!.count}'),
      'not_available' => returning
          ? (trip == null ? 'Return the package to the sender' : 'Return the package for ${r['recipient_name'] ?? 'drop-off ${trip!.stop}'} to the sender')
          : phase == 'handed_back' ? 'The sender confirms the return' : 'Wait here for the sender\'s answer',
      _ => RiderStages.label(status),
    };
    final cashHere = cash && !paid && !returning &&
        ((timing == 'Pay at pickup' && atPickup) || (timing == 'Pay at delivery' && !atPickup) ||
         (((r['paid_so_far_gmd'] as num?) ?? 0) > 0 && !atPickup));
    Widget chip(String text, Color bg, Color fg) => Container(
      margin: const EdgeInsets.only(right: 6, top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(color: fg, fontWeight: FontWeight.bold)));

    final essentials = <Widget>[
      Text(headline, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, height: 1.15)),
      const SizedBox(height: 6),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(atPickup ? Icons.radio_button_checked : Icons.place, color: atPickup ? const Color(0xFFB45309) : null),
        const SizedBox(width: 8),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(place, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          Text('${atPickup ? 'Sender' : 'Receiver'}: $who', style: TextStyle(color: scheme.onSurfaceVariant)),
          if (landmarks.trim().isNotEmpty && landmarks != 'null') ...[
            Text('Note: $landmarks', style: const TextStyle(fontWeight: FontWeight.w600)),
            TranslateLink(landmarks),
          ],
        ])),
        if (phones.isNotEmpty) IconButton.filledTonal(
          tooltip: tr('Call ${phones.first}'), icon: const Icon(Icons.call),
          onPressed: () => _callPerson(atPickup ? 'sender' : 'recipient', phones.first)),
        IconButton.filledTonal(tooltip: tr('Write a message'), icon: const Icon(Icons.chat_bubble_outline),
          onPressed: () => _writeTo(atPickup ? 'sender' : 'recipient', phones.isEmpty ? null : phones.first, ask: true)),
      ]),
      Wrap(children: [
        if (cashHere) chip('Collect ${gmd(toCollect)} cash here', const Color(0xFFFFF1B8), const Color(0xFF806000)),
        if (!cash && !paid) chip('${r['payment_method'] ?? 'Online'} · not paid yet', const Color(0xFFFFE8D6), const Color(0xFF7A2E0E)),
        if (trip != null && atPickup && !returning) chip('${trip!.count} packages', const Color(0xFFE7EAF6), const Color(0xFF1B2A4A)),
        if (paid) chip('Paid', const Color(0xFFDDF3E4), const Color(0xFF187344)),
        if (r['fragile'] == true) chip('Fragile', const Color(0xFFFFE1E1), const Color(0xFFB42318)),
        chip('${r['parcel_size'] ?? 'Package'}', const Color(0xFFE7EAF6), const Color(0xFF1B2A4A)),
      ]),
      if (DispatchServer.mapOrNull(r['food']) case final f? when !_hasParcel) FoodCard(food: f, rider: true),
      if (goods case final g? when !returning) GoodsRiderBox(goods: g, collected: _hasParcel),
      // "Navigate" and "I have arrived" (10 minutes free waiting starts there).
      if (!returning && status == 'heading_to_pickup')
        RiderArrivalPanel(deliveryId: '${r['delivery_id']}', atPickup: true,
          target: pickup, onArrival: (t) => _arrival(true, t)),
      if (!returning && status == 'on_the_way')
        RiderArrivalPanel(deliveryId: '${r['delivery_id']}', atPickup: false,
          target: drop, onArrival: (t) => _arrival(false, t)),
      if (absent) _absentCard(),
      if ((status == 'assigned' || status == 'collected' || returning) && (atPickup ? pickup : drop) != null) Padding(
        padding: const EdgeInsets.only(top: 10),
        child: SizedBox(height: 44, child: FilledButton.tonalIcon(
          onPressed: () {
            final t = (atPickup ? pickup : drop)!;
            launchUrl(Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${t.latitude},${t.longitude}'
                '&travelmode=two-wheeler&dir_action=navigate'), mode: LaunchMode.externalApplication);
          },
          icon: const Icon(Icons.navigation_outlined),
          label: Text(atPickup ? 'Navigate to the pickup' : 'Navigate to the destination'))),
      ),
      if (cashDueNow) Padding(padding: const EdgeInsets.only(top: 10), child: _payment()),
      if (returning) ...[
        const SizedBox(height: 12),
        SizedBox(height: 46, child: FilledButton(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFA34A16), foregroundColor: Colors.white),
          onPressed: busy ? null : () => _handover(returned: true),
          child: Text(busy ? 'Saving…' : 'Package returned to sender',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        )),
      ],
      if (extraDue && arrivedHere && !cashDueNow) _extraCash(),
      if (next != null && !cashDueNow && !extraDue && !returning && arrivedHere) ...[
        const SizedBox(height: 12),
        if (reason != null) Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(reason, style: const TextStyle(color: Color(0xFFB42318), fontWeight: FontWeight.w600)),
        ),
        SizedBox(height: 50, child: FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
          onPressed: busy || reason != null ? null : _advance,
          child: Text(busy ? 'Saving…' : _unsaved != null ? 'Try again – the photo is kept' : _nextLabel(next), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        )),
      ],
      _absentButton(),
    ];

    final more = <Widget>[
      const Divider(height: 28),
      if (trip != null) ...[
        const Text('All drop-offs', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        RiderStopsList(trip: trip!),
        const Divider(height: 28),
      ],
      Text('Delivery ${r['reference'] ?? ''}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      _steps(),
      const SizedBox(height: 8),
      _person(Icons.radio_button_checked, '${r['pickup_label'] ?? ''}', '${r['pickup_landmarks'] ?? ''}',
        'Sender: ${nameFor(r['sender_name'])}', r['sender_phones'], 'sender'),
      _person(Icons.place, '${r['destination_label'] ?? ''}', '${r['destination_landmarks'] ?? ''}',
        'Receiver: ${nameFor(r['recipient_name'])}', r['recipient_phones'], 'recipient'),
      Text('${r['parcel_size'] ?? 'Package'}${r['fragile'] == true ? ' · Fragile – handle with care' : ''}'),
      if (!cashDueNow) Padding(padding: const EdgeInsets.only(top: 10), child: _payment()),
      const SizedBox(height: 10),
      RiderEarningsLine(data: r),
      if (!returning) _fareCard(),
      if ((status == 'assigned' || status == 'heading_to_pickup' || status == 'collected' || status == 'on_the_way')
          && !secondTry && fareStatus != 'awaiting_customer') Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: busy ? null : () => _changeAddress(pickup: status == 'assigned' || status == 'heading_to_pickup'),
          icon: const Icon(Icons.alt_route),
          label: Text(status == 'assigned' || status == 'heading_to_pickup'
              ? 'Change pickup address' : 'Change drop-off address'),
        ),
      ),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...essentials, ...more]);
  }

  @override
  Widget build(BuildContext context) {
    final pickup = _point(r['pickup_lat'], r['pickup_lng']);
    final drop = _point(r['destination_lat'], r['destination_lng']);
    final next = mine ? RiderStages.next(status) : null;
    final reason = blocked;
    if (widget.sheet && mine) return _sheetView(pickup, drop, next, reason);
    final back = status == 'returned' || phase == 'handed_back';
    final done = status == 'delivered' || back;
    final ended = status == 'cancelled' || !mine && !done;
    final header = Row(children: [
      Icon(done ? Icons.check_circle : ended ? Icons.cancel_outlined : Icons.two_wheeler,
        color: done ? Colors.green.shade700 : ended ? Colors.grey : const Color(0xFFF59E0B)),
      const SizedBox(width: 8),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.compact ? (trip == null ? 'Your current delivery' : 'Your current trip · drop-off ${trip!.stop} of ${trip!.count}')
            : '${r['reference'] ?? ''}',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        Text(ended && !done ? 'Cancelled or taken back by Dispatch'
            : phase == 'handed_back' ? 'Given back · the sender must confirm' : RiderStages.label(status),
          style: TextStyle(fontWeight: FontWeight.w600,
            color: done ? Colors.green.shade700 : ended ? Colors.grey : const Color(0xFFB45309))),
      ])),
      if (widget.onOpen != null) const Icon(Icons.chevron_right),
    ]);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.onOpen != null) InkWell(onTap: widget.onOpen, child: header) else header,
          if (!widget.compact) ...[
            const SizedBox(height: 12),
            _steps(),
            if (pickup != null && drop != null) Padding(
              padding: const EdgeInsets.only(top: 12),
              child: OfferRouteMap(pickup: pickup, drop: drop),
            ),
          ],
          const SizedBox(height: 8),
          _person(Icons.radio_button_checked, '${r['pickup_label'] ?? ''}', '${r['pickup_landmarks'] ?? ''}',
            'Sender: ${nameFor(r['sender_name'])}', r['sender_phones'], 'sender'),
          _person(Icons.place, '${r['destination_label'] ?? ''}', '${r['destination_landmarks'] ?? ''}',
            'Receiver: ${nameFor(r['recipient_name'])}', r['recipient_phones'], 'recipient'),
          Text('${r['parcel_size'] ?? 'Package'}${r['fragile'] == true ? ' · Fragile – handle with care' : ''}'),
          if (mine || status == 'delivered') Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton.icon(
              onPressed: _openChat,
              icon: const Icon(Icons.chat_bubble_outline),
              label: const Text('Message the customer in the app'),
            ),
          ),
          // Step 1 at each place: navigate, then "I have arrived" (150 m; then 10 minutes free waiting).
          // Cash and "Parcel collected/delivered" unlock only after that.
          if (mine && !returning && status == 'heading_to_pickup')
            RiderArrivalPanel(deliveryId: '${r['delivery_id']}', atPickup: true,
              target: _point(r['pickup_lat'], r['pickup_lng']), onArrival: (t) => _arrival(true, t)),
          if (mine && !returning && status == 'on_the_way')
            RiderArrivalPanel(deliveryId: '${r['delivery_id']}', atPickup: false,
              target: _point(r['destination_lat'], r['destination_lng']), onArrival: (t) => _arrival(false, t)),
          const SizedBox(height: 10),
          if (DispatchServer.mapOrNull(r['food']) case final f? when !ended && !_hasParcel) FoodCard(food: f, rider: true),
          if (goods case final g? when !ended && !done && !returning) GoodsRiderBox(goods: g, collected: _hasParcel),
          if (!ended) _payment(),
          const SizedBox(height: 10),
          RiderEarningsLine(data: r),
          if (absent && mine) _absentCard(),
          if (done && !widget.compact) _ProofPhoto(data: r),
          if (returning && mine) ...[
            const SizedBox(height: 12),
            SizedBox(height: 46, child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFA34A16), foregroundColor: Colors.white),
              onPressed: busy ? null : () => _handover(returned: true),
              child: Text(busy ? 'Saving…' : 'Package returned to sender',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            )),
          ],
          // One main action at a time: while cash is due, "Confirm cash received" (in the cash box)
          // is the next step; the stage button appears once the cash is confirmed.
          if (next != null && !cashDueNow && !returning && !arrivedHere && mine) Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text('Next: tap "I have arrived" when you are there. '
                '${cash && !paid ? 'Then confirm the cash, then ' : 'Then '}'
                '${status == 'heading_to_pickup' ? '"Package collected".' : '"Package delivered".'}',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
          if (mine && extraDue && arrivedHere && !cashDueNow) _extraCash(),
          if (next != null && !cashDueNow && !extraDue && !returning && arrivedHere) ...[
            const SizedBox(height: 12),
            if (reason != null) Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(reason, style: const TextStyle(color: Color(0xFFB42318), fontWeight: FontWeight.w600)),
            ),
            SizedBox(height: 46, child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
              onPressed: busy || reason != null ? null : _advance,
              child: Text(busy ? 'Saving…' : _unsaved != null ? 'Try again – the photo is kept' : _nextLabel(next), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            )),
          ],
          if (mine && !returning) _fareCard(),
          if ((status == 'assigned' || status == 'heading_to_pickup' || status == 'collected' || status == 'on_the_way')
              && mine && !secondTry && fareStatus != 'awaiting_customer') Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : () => _changeAddress(pickup: status == 'assigned' || status == 'heading_to_pickup'),
              icon: const Icon(Icons.alt_route),
              label: Text(status == 'assigned' || status == 'heading_to_pickup'
                  ? 'Change pickup address' : 'Change drop-off address'),
            ),
          ),
          if (mine) _absentButton(),
          if (widget.compact && widget.onOpen != null) Align(
            alignment: Alignment.centerRight,
            child: TextButton(onPressed: widget.onOpen, child: const Text('Open delivery details')),
          ),
        ],
      )),
    );
  }
}

/// Full page for one of the rider's deliveries (current or past).
/// Checks the server every 10 seconds, e.g. for a payment confirmation.
class RiderDeliveryPage extends StatefulWidget {
  const RiderDeliveryPage({super.key, required this.deliveryId, this.initial});
  final String deliveryId;
  final Map<String, dynamic>? initial;

  @override
  State<RiderDeliveryPage> createState() => _RiderDeliveryPageState();
}

class _RiderDeliveryPageState extends State<RiderDeliveryPage> {
  Map<String, dynamic>? data;
  String? error;
  Timer? timer;
  /// The delivery shown; with several drop-offs it moves on to the next one by itself.
  late String id = widget.deliveryId;

  static bool _toDeliver(Map<String, dynamic>? d) => d != null &&
      const ['assigned', 'heading_to_pickup', 'collected', 'on_the_way'].contains('${d['status'] ?? ''}');

  /// New information about this delivery. When this drop-off has just been finished (or its parcel
  /// must go back later), the next one opens.
  void _show(Map<String, dynamic> d) {
    final justDone = _toDeliver(data) && !_toDeliver(d);
    final next = RiderTrip.of(d)?.currentId;
    final before = data;
    setState(() { data = d; error = null; id = '${d['delivery_id'] ?? id}'; });
    // Also when the sender's answer sends the rider to another parcel of the trip.
    final follow = justDone || (before != null && d['status'] == 'not_available' && '${before['offer_status']}' == 'accepted');
    if (follow && next != null && next != id && '${d['offer_status']}' != 'released') _open(next, delivered: d['status'] == 'delivered');
  }

  bool _opening = false;
  Future<void> _open(String next, {bool delivered = false}) async {
    setState(() { id = next; _opening = true; });
    await _load();
    if (!mounted) return;
    setState(() => _opening = false);
    final d = data;
    final trip = d == null ? null : RiderTrip.of(d);
    if (!delivered || d == null || trip == null || '${d['delivery_id']}' != next) return;
    // The page of the next drop-off looks the same: say clearly that the first one is finished,
    // so that a second tap does not land on "I have arrived".
    await showDialog<void>(context: context, barrierDismissible: false, builder: (dialog) => AlertDialog(
      icon: const Icon(Icons.check_circle, color: Color(0xFF187344), size: 44),
      title: const Text('Delivered. Well done!'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Next: drop-off ${trip.stop} of ${trip.count}', style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        Text(nameFor(d['recipient_name'])),
        Text('${d['destination_label'] ?? ''}'),
      ]),
      actions: [FilledButton(onPressed: () => Navigator.pop(dialog), child: const Text('Go on'))],
    ));
  }

  @override
  void initState() {
    super.initState();
    data = widget.initial;
    _load();
    timer = Timer.periodic(const Duration(seconds: 10), (_) => _load());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final asked = id;
      final answer = await DispatchServer.riderDelivery(asked);
      // An answer about the drop-off before this one arrives too late: ignore it.
      if (mounted && answer.isNotEmpty && asked == id) _show(answer);
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  final _map = SyMapController();

  static LatLng? _pt(Object? lat, Object? lng) =>
      lat is num && lng is num ? LatLng(lat.toDouble(), lng.toDouble()) : null;

  /// Active delivery (like Glovo / the customer's screen): the map fills the screen and the
  /// essentials sit in a panel that slides up; everything else is further up the panel.
  Widget _fullScreen(BuildContext context, Map<String, dynamic> d) {
    final status = '${d['status'] ?? ''}';
    final returning = d['status'] == 'not_available' && d['return_started_at'] != null;
    final toPickup = status == 'assigned' || status == 'heading_to_pickup' || returning;
    final top = MediaQuery.of(context).padding.top;
    final height = MediaQuery.of(context).size.height;
    const sheetStart = 0.42;
    Widget round(IconData icon, String tip, VoidCallback onTap) => Material(
      color: Theme.of(context).colorScheme.surface, shape: const CircleBorder(), elevation: 4,
      child: IconButton(tooltip: tip, icon: Icon(icon), onPressed: onTap));
    return Scaffold(body: Stack(children: [
      Positioned.fill(child: RiderLiveMap(
        pickup: _pt(d['pickup_lat'], d['pickup_lng']), drop: _pt(d['destination_lat'], d['destination_lng']),
        toPickup: toPickup, controller: _map, trip: RiderTrip.of(d), bottomPadding: height * sheetStart)),
      Positioned(top: top + 10, left: 12, child: round(Icons.arrow_back, 'Back', () => Navigator.maybePop(context))),
      Positioned(top: top + 10, right: 12, child: round(Icons.refresh, 'Refresh', _load)),
      DraggableScrollableSheet(
        initialChildSize: sheetStart, minChildSize: 0.18, maxChildSize: 0.94, snap: true,
        snapSizes: const [sheetStart],
        builder: (context, scroll) => Material(
          elevation: 12,
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          child: ListView(controller: scroll, padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom), children: [
            Center(child: Container(width: 44, height: 5, margin: const EdgeInsets.only(bottom: 14),
              decoration: BoxDecoration(color: Colors.grey.shade400, borderRadius: BorderRadius.circular(3)))),
            if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
            RiderDeliveryFlow(key: ValueKey('flow-${d['delivery_id']}'), data: d, sheet: true, onChanged: _show),
          ]),
        ),
      ),
    ]));
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    if (_opening) {
      return const Scaffold(body: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        CircularProgressIndicator(), SizedBox(height: 16), Text('Opening the next drop-off…'),
      ])));
    }
    if (d != null && '${d['offer_status'] ?? 'accepted'}' == 'accepted' &&
        const ['assigned', 'heading_to_pickup', 'collected', 'on_the_way', 'not_available'].contains('${d['status'] ?? ''}')) {
      return _fullScreen(context, d);
    }
    // Several drop-offs: one page for the whole trip, with the proof photo of every recipient.
    if (d != null && RiderTrip.of(d) != null && '${d['offer_status']}' == 'completed') {
      return _TripReport(data: d, onContinue: _open);
    }
    return Scaffold(
      appBar: AppBar(title: Text(d == null ? 'Delivery' : 'Delivery ${d['reference'] ?? ''}')),
      body: d == null
          ? Center(child: error == null ? const CircularProgressIndicator() : Text(error!))
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.all(16), children: [
                if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
                RiderDeliveryFlow(data: d, onChanged: _show),
              ]),
            ),
    );
  }
}

/// A trip after a drop-off is finished: total earnings, payment, and every recipient with the
/// time, the proof-of-delivery photo and the rating.
class _TripReport extends StatefulWidget {
  const _TripReport({required this.data, required this.onContinue});
  final Map<String, dynamic> data;
  final ValueChanged<String> onContinue;
  @override
  State<_TripReport> createState() => _TripReportState();
}

class _TripReportState extends State<_TripReport> {
  /// Full details per drop-off, as they arrive from the server.
  late final Map<String, Map<String, dynamic>> details = {'${widget.data['delivery_id']}': widget.data};
  String? problem;

  RiderTrip get trip => RiderTrip.of(widget.data)!;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    String? failed;
    for (final s in trip.stops) {
      final id = '${s['delivery_id']}';
      try {
        final d = await DispatchServer.riderDelivery(id);
        if (!mounted) return;
        if (d.isNotEmpty) setState(() => details[id] = d);
      } catch (e) {
        failed = DispatchServer.friendly(e);
      }
    }
    if (mounted) setState(() => problem = failed);
  }

  @override
  Widget build(BuildContext context) {
    final t = trip;
    final r = widget.data;
    final pickup = r['pickup_lat'] is num && r['pickup_lng'] is num
        ? LatLng((r['pickup_lat'] as num).toDouble(), (r['pickup_lng'] as num).toDouble()) : null;
    final loaded = [for (final s in t.stops) if (details['${s['delivery_id']}'] != null) details['${s['delivery_id']}']!];
    final all = loaded.length == t.stops.length;
    final pay = RiderPay.round(loaded.fold<num>(0, (sum, d) => sum + RiderPay.of(d)));
    final next = t.currentId;
    return Scaffold(
      appBar: AppBar(title: Text('Trip · ${t.count} drop-offs')),
      body: RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(16), children: [
        if (problem != null) Text(problem!, style: const TextStyle(color: Color(0xFFB42318))),
        if (next != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: SizedBox(height: 50, child: FilledButton(
          onPressed: () => widget.onContinue(next),
          child: const Text('Continue the trip', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold))))),
        Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(t.finished ? 'Your earnings for the whole trip' : 'Your earnings so far'),
          Text(all ? gmd(pay) : '…', style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w800)),
          if (t.stops.any((s) => s['phase'] == 'handed_back')) const Text('A returned package is added when the sender confirms it.'),
          const SizedBox(height: 8),
          Text('${r['payment_status'] == 'paid' ? (r['paid_via'] == 'cash' ? 'Cash received' : 'Paid by ${r['payment_method'] ?? 'mobile money'}') : 'Not paid yet'}'
              ' · ${gmd(t.total)} for the whole trip', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text('From ${r['pickup_label'] ?? ''}\nSender: ${nameFor(r['sender_name'])}'),
          if (pickup != null) Padding(padding: const EdgeInsets.only(top: 12), child: RiderTripMap(pickup: pickup, trip: t)),
        ]))),
        for (final s in t.stops) _stop(s, details['${s['delivery_id']}']),
      ])),
    );
  }

  Widget _stop(Map<String, dynamic> s, Map<String, dynamic>? d) {
    final status = RiderTrip.statusOf(s);
    return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(radius: 15, backgroundColor: const Color(0xFF1B2A4A),
          child: Text('${s['stop']}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(nameFor(s['recipient_name']), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          Text('${s['label'] ?? ''}'),
          Text('${status.text}${(s['delivered_at'] ?? s['handed_back_at']) == null ? '' : ' · ${riderTime(s['delivered_at'] ?? s['handed_back_at'])}'}',
            style: TextStyle(color: status.color, fontWeight: FontWeight.w600)),
          Text('${s['reference'] ?? ''}', style: Theme.of(context).textTheme.bodySmall),
        ])),
        if (d != null) Text(gmd(RiderPay.of(d)), style: const TextStyle(fontWeight: FontWeight.bold)),
      ]),
      if (d == null) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator())
      else if (d['status'] == 'delivered' || d['status'] == 'returned' || s['phase'] == 'handed_back') _ProofPhoto(key: ValueKey('proof-${s['delivery_id']}'), data: d),
    ])));
  }
}

/// Time left for the sender to choose (5 minutes after the last drop-off).
class _AnswerClock extends StatefulWidget {
  const _AnswerClock({super.key, required this.seconds, required this.paying, required this.sender, required this.extra});
  final int? seconds;
  final bool paying;
  final String sender;
  final num extra;
  @override
  State<_AnswerClock> createState() => _AnswerClockState();
}

class _AnswerClockState extends State<_AnswerClock> {
  late final DateTime until = DateTime.now().add(Duration(seconds: widget.seconds ?? 300));
  Timer? tick;

  @override
  void initState() {
    super.initState();
    tick = Timer.periodic(const Duration(seconds: 1), (_) { if (mounted) setState(() {}); });
  }

  @override
  void dispose() {
    tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = until.difference(DateTime.now());
    final text = left.isNegative ? '0:00' : '${left.inMinutes}:${(left.inSeconds % 60).toString().padLeft(2, '0')}';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(text, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: Color(0xFF7A2E0E))),
      Text(widget.paying
          ? '${widget.sender} wants you to try again and is paying ${gmd(widget.extra)} now. Wait here.'
          : '${widget.sender} is choosing: try again, or take the package back. Without an answer you take it back.',
        style: const TextStyle(color: Color(0xFF7A2E0E))),
    ]);
  }
}

class _HandoverResult {
  const _HandoverResult(this.photo, this.handover);
  final String photo;
  final Map<String, dynamic> handover;
}

/// Who received the parcel, and the required proof-of-delivery photo.
class _HandoverDialog extends StatefulWidget {
  const _HandoverDialog({required this.recipient, required this.returned});
  final String recipient;
  final bool returned;
  @override
  State<_HandoverDialog> createState() => _HandoverDialogState();
}

class _HandoverDialogState extends State<_HandoverDialog> {
  static const relationships = ['Family member', 'Neighbour', 'Colleague', 'Security / gatekeeper', 'Shop attendant', 'Friend', 'Other'];
  String type = 'recipient';
  String? relationship;
  String how = 'By phone';
  String? photo;
  final name = TextEditingController(), phone = TextEditingController(), otherRelationship = TextEditingController();

  @override
  void dispose() {
    name.dispose(); phone.dispose(); otherRelationship.dispose();
    super.dispose();
  }

  bool get ready {
    if (photo == null) return false;
    if (widget.returned || type == 'recipient') return true;
    final rel = relationship == 'Other' ? otherRelationship.text.trim() : relationship;
    return EnglishName.of(name).isNotEmpty && PhoneRule.valid(phone.text) && (rel ?? '').isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    // If Android closed the app while the camera was open, the photo is handed back now.
    SpectrumPhotos.recoverLostPhoto('proof').then((path) {
      if (path != null && mounted) setState(() => photo = path);
    });
  }

  Future<void> _takePhoto() async {
    final path = await SpectrumPhotos.takePhoto('proof');
    if (path != null && mounted) setState(() => photo = path);
  }

  void _confirm() {
    final other = !widget.returned && type == 'someone_else';
    Navigator.pop(context, _HandoverResult(photo!, {
      'type': widget.returned ? 'returned' : type,
      if (other) 'name': EnglishName.of(name),
      if (other) 'relationship': relationship == 'Other' ? otherRelationship.text.trim() : relationship,
      if (other) 'phone': phone.text.trim(),
      if (other) 'how': how,
    }));
  }

  @override
  Widget build(BuildContext context) {
    final other = !widget.returned && type == 'someone_else';
    final current = photo;
    return Scaffold(
      appBar: AppBar(title: Text(widget.returned ? 'Give the package back' : 'Hand over the package')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (!widget.returned) ...[
          RadioGroup<String>(
            groupValue: type,
            onChanged: (v) => setState(() => type = v ?? 'recipient'),
            child: Column(children: [
              RadioListTile<String>(value: 'recipient', contentPadding: EdgeInsets.zero, dense: true,
                title: Text('Handed to ${widget.recipient}')),
              const RadioListTile<String>(value: 'someone_else', contentPadding: EdgeInsets.zero, dense: true,
                title: Text('Handed to someone else, as the receiver or sender agreed')),
            ]),
          ),
        ],
        if (other) ...[
          TextField(controller: name, textCapitalization: TextCapitalization.words, onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Their full name *', border: OutlineInputBorder())),
          EnglishName(name, onChanged: () => setState(() {})),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: relationship,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Relationship to the receiver *', border: OutlineInputBorder()),
            items: relationships.map((x) => DropdownMenuItem(value: x, child: Text(x))).toList(),
            onChanged: (v) => setState(() => relationship = v),
          ),
          if (relationship == 'Other') Padding(
            padding: const EdgeInsets.only(top: 8),
            child: TextField(controller: otherRelationship, onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(labelText: 'Please specify *', border: OutlineInputBorder())),
          ),
          const SizedBox(height: 8),
          PhoneBox(controller: phone, label: 'Their phone number *', onChanged: (_) => setState(() {})),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: how,
            decoration: const InputDecoration(labelText: 'How the receiver agreed *', border: OutlineInputBorder()),
            items: const ['By phone', 'By chat / SMS'].map((x) => DropdownMenuItem(value: x, child: Text(x))).toList(),
            onChanged: (v) => setState(() => how = v ?? 'By phone'),
          ),
        ],
        const SizedBox(height: 12),
        Text(widget.returned ? 'Photo of the package back with the sender *' : 'Proof-of-delivery photo *',
          style: const TextStyle(fontWeight: FontWeight.bold)),
        const Text('Show the package and the place.', style: TextStyle(fontSize: 12)),
        const SizedBox(height: 6),
        if (current != null) ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.file(File(current), height: 200, width: double.infinity, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const Text('Photo taken.')),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _takePhoto,
          icon: const Icon(Icons.photo_camera_outlined),
          label: Text(photo == null ? 'Take the photo' : 'Take it again'),
        ),
        const SizedBox(height: 20),
        SizedBox(height: 50, child: FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
          onPressed: ready ? _confirm : null,
          child: Text(widget.returned ? 'Given back to the sender' : 'Confirm delivered',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        )),
        if (!ready) Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(photo == null ? 'Take the photo to continue.' : 'Fill in the details marked *.',
            style: const TextStyle(fontSize: 12)),
        ),
      ]),
    );
  }
}

/// The proof-of-delivery photo and who received the parcel (past deliveries).
class _ProofPhoto extends StatelessWidget {
  const _ProofPhoto({super.key, required this.data});
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final type = data['status'] == 'not_available' ? 'returned' : '${data['handover_type'] ?? ''}';
    final who = switch (type) {
      'someone_else' => 'Handed to ${data['handover_name'] ?? 'someone else'}, as the receiver agreed',
      'returned' => 'Returned to the sender',
      _ => 'Handed to ${data['recipient_name'] ?? 'the receiver'}',
    };
    final stars = (data['customer_rating'] as num?)?.toInt();
    final comment = '${data['rating_comment'] ?? ''}'.trim();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(stars == null ? 'Not rated by the customer yet'
            : 'Customer rating: ${'★' * stars}${'☆' * (5 - stars)}${comment.isEmpty || comment == 'null' ? '' : ' · "$comment"'}',
          style: const TextStyle(fontWeight: FontWeight.w600, color: Color(0xFFB45309))),
        const SizedBox(height: 4),
        Text(who, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        DeliveryPhotoView(path: data['delivery_photo_path'] as String?),
      ]),
    );
  }
}

/// Shows a proof-of-delivery photo from the server (link valid for one hour).
class DeliveryPhotoView extends StatefulWidget {
  const DeliveryPhotoView({super.key, required this.path});
  final String? path;
  @override
  State<DeliveryPhotoView> createState() => _DeliveryPhotoViewState();
}

class _DeliveryPhotoViewState extends State<DeliveryPhotoView> {
  /// Asked once, so the photo is not downloaded again each time the page refreshes.
  late Future<String?> link = DispatchServer.deliveryPhotoLink(widget.path);

  @override
  void didUpdateWidget(covariant DeliveryPhotoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) link = DispatchServer.deliveryPhotoLink(widget.path);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: link,
    builder: (context, snapshot) {
      final url = snapshot.data;
      if (url == null) {
        return snapshot.connectionState == ConnectionState.done ? const SizedBox.shrink() : const LinearProgressIndicator();
      }
      return GestureDetector(
        onTap: () => showDialog<void>(context: context, builder: (dialog) => Dialog(
          insetPadding: const EdgeInsets.all(8),
          child: InteractiveViewer(child: Image.network(url, fit: BoxFit.contain)),
        )),
        child: ClipRRect(borderRadius: BorderRadius.circular(10),
          child: Image.network(url, height: 160, width: double.infinity, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const Text('Could not open the photo.'))),
      );
    },
  );
}
