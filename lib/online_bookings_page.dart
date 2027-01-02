import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'reading_help.dart' show TranslateLink;

import 'finance_service.dart';

import 'brand_title.dart';
import 'finance_widgets.dart' show gmd;
import 'dispatch_documents.dart' show DispatchDocumentsPage;
import 'rider_documents_page.dart' show RiderFace;
import 'goods_debt.dart';
import 'service_hours.dart' show ClosedNotice;
import 'goods_payment.dart' show Goods;
import 'info_button.dart';
import 'online_chat_page.dart';
import 'online_rider_delivery.dart' show DeliveryPhotoView;
import 'rider_admin.dart';
import 'dispatch_home.dart';
import 'dispatch_live_map.dart';
import 'dispatch_money.dart';
import 'dispatch_riders.dart';
import 'signups_page.dart' show SignupsPage;
import 'reason_dialog.dart';
import 'stat_tile.dart';
import 'supabase/dispatch_server.dart';
import 'trip_stops.dart';
import 'whatsapp_booking.dart';
import 'phone_box.dart' show PhoneRule;

/// The live Dispatch board (bookings and riders from the server), shared by
/// the Dispatch tabs. Refreshes every 8 seconds while any tab is open.
class DispatchBoard extends ChangeNotifier {
  DispatchBoard._();
  static final instance = DispatchBoard._();

  Map<String, dynamic>? data;
  String? error;
  bool busy = false;
  bool _loading = false;
  int _users = 0;
  Timer? _timer;

  List<Map<String, dynamic>> get deliveries => DispatchServer.listOf(data?['deliveries']);
  List<Map<String, dynamic>> get riders => DispatchServer.listOf(data?['riders']);

  void attach() {
    _users++;
    _timer ??= Timer.periodic(const Duration(seconds: 8), (_) => refresh());
    refresh();
  }

  void detach() {
    _users--;
    if (_users <= 0) {
      _users = 0;
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> refresh() async {
    if (_loading) return;
    _loading = true;
    try {
      data = await DispatchServer.board();
      error = null;
    } catch (e) {
      final text = DispatchServer.friendly(e);
      error = text.contains('Only Dispatch') ? 'This account does not have the Dispatch role.' : text;
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  /// Runs a Dispatch action, shows the server's answer and refreshes.
  Future<void> run(BuildContext context, Future<Map<String, dynamic>> Function() action) async {
    if (busy) return;
    busy = true;
    notifyListeners();
    final messenger = ScaffoldMessenger.of(context);
    String message;
    try {
      final answer = await action();
      message = '${answer['message'] ?? ''}';
    } catch (e) {
      message = DispatchServer.friendly(e);
    }
    busy = false;
    if (message.isNotEmpty) messenger.showSnackBar(SnackBar(content: Text(message)));
    await refresh();
  }
}

/// Keeps a Dispatch tab connected to the live board.
class _BoardView extends StatefulWidget {
  const _BoardView({required this.builder});
  final Widget Function(BuildContext context, DispatchBoard board) builder;
  @override
  State<_BoardView> createState() => _BoardViewState();
}

class _BoardViewState extends State<_BoardView> {
  final board = DispatchBoard.instance;

  @override
  void initState() {
    super.initState();
    board.attach();
  }

  @override
  void dispose() {
    board.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: board,
    builder: (context, _) => widget.builder(context, board),
  );
}

// ---------------------------------------------------------------------------
// Grouping and wording

class DispatchGroups {
  static const waitingStates = {'offering', 'searching', 'scheduled', 'no_rider', 'awaiting_payment', 'awaiting_restaurant', 'cooking'};
  static const activeStates = {'assigned', 'heading_to_pickup', 'collected', 'on_the_way', 'not_available'};

  static String state(Map<String, dynamic> r) => '${r['search_state']}';
  static bool waiting(Map<String, dynamic> r) => waitingStates.contains(state(r));
  static bool active(Map<String, dynamic> r) => activeStates.contains(state(r));
  static bool done(Map<String, dynamic> r) => !waiting(r) && !active(r);
  static bool open(Map<String, dynamic> r) => !const ['delivered', 'cancelled', 'returned'].contains(state(r));
  static bool paymentToConfirm(Map<String, dynamic> r) {
    final method = '${r['payment_method'] ?? ''}';
    return open(r) && '${r['payment_status']}' != 'paid' && method.isNotEmpty && method != 'Cash';
  }

  /// One entry per booking: the drop-offs of one trip together, in order.
  static List<List<Map<String, dynamic>>> jobs(Iterable<Map<String, dynamic>> rows) {
    final out = <String, List<Map<String, dynamic>>>{};
    for (final r in rows) {
      final trip = DispatchServer.mapOrNull(r['trip']);
      out.putIfAbsent('${trip?['trip_id'] ?? r['id']}', () => []).add(r);
    }
    for (final j in out.values) {
      j.sort((a, b) => _stop(a).compareTo(_stop(b)));
    }
    return out.values.toList();
  }

  static num _stop(Map<String, dynamic> r) => (DispatchServer.mapOrNull(r['trip'])?['stop'] as num?) ?? 1;

  // A trip is in one list only: waiting, then active until its last parcel is finished, then done.
  static bool jobWaiting(List<Map<String, dynamic>> j) => j.any(waiting);
  static bool jobActive(List<Map<String, dynamic>> j) => !jobWaiting(j) && j.any(active);
  static bool jobDone(List<Map<String, dynamic>> j) => !j.any(waiting) && !j.any(active);
  /// The payment of a trip is kept on drop-off 1.
  static bool jobPaymentToConfirm(List<Map<String, dynamic>> j) => paymentToConfirm(j.first);

  static bool today(Object? iso) {
    final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    if (t == null) return false;
    final now = DateTime.now();
    return t.year == now.year && t.month == now.month && t.day == now.day;
  }
}

String _when(Object? iso) {
  final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (t == null) return '';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.day)}/${two(t.month)} ${two(t.hour)}:${two(t.minute)}';
}

String _lastOffer(Map<String, dynamic>? o) {
  if (o == null) return 'no rider available yet';
  final name = '${o['rider_name'] ?? 'Rider'}';
  switch ('${o['status']}') {
    case 'rejected':
      return '$name declined${o['reason'] == null ? '' : ' (${o['reason']})'}';
    case 'expired':
      return '$name did not answer';
    case 'released':
      return 'taken back from $name';
    default:
      return 'no other rider available yet';
  }
}

String _status(Map<String, dynamic> r) {
  final last = DispatchServer.mapOrNull(r['last_offer']);
  switch ('${r['search_state']}') {
    case 'offering':
      return 'Offered to ${last?['rider_name'] ?? 'a rider'} · ${last?['seconds_left'] ?? ''} s left';
    case 'searching':
      return 'Looking for a rider · ${_lastOffer(last)}';
    case 'no_rider':
      return 'No rider found · ${_lastOffer(last)}';
    case 'scheduled':
      return r['scheduled_for'] == null ? 'Paid while closed · riders are asked when we open'
          : 'Scheduled for ${_when(r['scheduled_for'])} · riders are offered 45 min before';
    case 'awaiting_restaurant':
      return 'Food · waiting for the restaurant';
    case 'cooking':
      return 'Food · being cooked, the rider is asked later';
    case 'awaiting_payment':
      return 'Waiting for the customer to pay · not offered to riders yet';
    case 'assigned':
      return 'Accepted by ${r['rider_name'] ?? 'a rider'}';
    case 'heading_to_pickup':
      return 'Heading to pickup · ${r['rider_name'] ?? ''}';
    case 'collected':
      return 'Collected by ${r['rider_name'] ?? 'the rider'}';
    case 'on_the_way':
      return 'On the way to the receiver · ${r['rider_name'] ?? ''}';
    case 'not_available':
      final p = DispatchServer.mapOrNull(r['parcel']);
      return switch ('${p?['phase']}') {
        'handed_back' => 'Given back to the sender · waiting for the sender to confirm',
        'returning' => 'Receiver not available · on the way back to the sender',
        'second_try' => 'Receiver not available · second try is next',
        _ => p?['decide_until'] == null ? 'Receiver not available · other drop-offs first'
            : p?['retry_method'] == 'online' ? 'Receiver not available · sender is paying for a second try'
            : 'Receiver not available · waiting for the sender\'s answer',
      };
    case 'returned':
      return 'Returned to the sender';
    case 'delivered':
      return 'Delivered by ${r['rider_name'] ?? 'the rider'}';
    case 'cancelled':
      return cancelledText(r);
    default:
      return '${r['status']}';
  }
}

/// "Cancelled by the customer: Price too high"
String cancelledText(Map<String, dynamic> r) {
  final c = DispatchServer.mapOrNull(r['cancelled']);
  final reason = '${c?['reason'] ?? ''}'.trim();
  final by = switch ('${c?['by']}') {
    'cancelled_by_customer' => 'Cancelled by the customer',
    'cancelled_by_dispatch' => 'Cancelled by Dispatch',
    'pickup_no_show' => 'Cancelled: the sender did not come to the pickup',
    'cancelled_unpaid' => 'Cancelled by itself',
    _ => 'Cancelled',
  };
  return reason.isEmpty ? by : '$by: $reason';
}

Color _statusColor(String state) => switch (state) {
  'no_rider' || 'not_available' || 'returned' => const Color(0xFFB42318),
  'searching' || 'offering' => const Color(0xFFB54708),
  'assigned' || 'heading_to_pickup' || 'collected' || 'on_the_way' || 'delivered' => const Color(0xFF187344),
  _ => const Color(0xFF667085),
};

// ---------------------------------------------------------------------------
// Cards

/// One booking with its status, payment and Dispatch actions (⋮ menu).
class DispatchBookingCard extends StatelessWidget {
  const DispatchBookingCard({super.key, required this.r});
  final Map<String, dynamic> r;

  /// The sender did not confirm in the app: Dispatch asked them by phone.
  Future<void> _confirmReturn(BuildContext context) async {
    final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: const Text('Package returned?'),
      content: Text('Confirm only after ${r['sender_name'] ?? 'the sender'} told you that the package is back.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Not yet')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Yes, returned')),
      ],
    ));
    if (yes == true && context.mounted) {
      await DispatchBoard.instance.run(context, () => DispatchServer.dispatchConfirmReturn('${r['id']}'));
    }
  }

  Future<void> _takeBack(BuildContext context) async {
    final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: const Text('Take this delivery back?'),
      content: Text('${r['reference']} is removed from ${r['rider_name'] ?? 'the rider'} and offered to other riders.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('No')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Take back')),
      ],
    ));
    if (yes == true && context.mounted) {
      await DispatchBoard.instance.run(context, () => DispatchServer.takeBack('${r['id']}'));
    }
  }

  Future<void> _cancel(BuildContext context) async {
    // Several drop-offs: before collection the whole trip is cancelled, afterwards only this one.
    final trip = r['trip'] is Map ? r['trip'] as Map : null;
    final collected = const ['collected', 'on_the_way', 'not_available'].contains('${r['status']}');
    final reason = await showDialog<String>(context: context, builder: (_) => ReasonDialog(
      title: 'Cancel this booking?', options: ReasonDialog.dispatchCancel,
      confirm: 'Cancel booking', back: 'Keep booking',
      note: trip == null ? null : Text(
        collected ? 'Only drop-off ${trip['stop']} is cancelled. The others continue.'
            : 'This cancels the whole trip: all ${trip['count']} drop-offs.',
        style: const TextStyle(fontWeight: FontWeight.bold)),
    ));
    if (reason != null && context.mounted) {
      await DispatchBoard.instance.run(context, () => DispatchServer.cancelDelivery('${r['id']}', reason));
    }
  }

  /// No rider has it yet, and riders may be asked now.
  bool get canSearch => const ['no_rider', 'searching', 'scheduled'].contains('${r['search_state']}');

  void searchAgain(BuildContext context) =>
      DispatchBoard.instance.run(context, () => DispatchServer.searchAgain('${r['id']}'));

  /// ⋮ on the card and on the page of the booking: the same actions in both places.
  Widget actions(BuildContext context) {
    final board = DispatchBoard.instance;
    final state = '${r['search_state']}';
    final waiting = canSearch;
    final canTakeBack = state == 'assigned' || state == 'heading_to_pickup';
    return PopupMenuButton<String>(
      enabled: !board.busy,
      onSelected: (choice) {
        if (choice == 'search') searchAgain(context);
        if (choice == 'back') _takeBack(context);
        if (choice == 'cancel') _cancel(context);
        if (choice == 'returned') _confirmReturn(context);
        if (choice == 'pay') board.run(context, () => DispatchServer.confirmPayment('${r['id']}'));
        if (choice == 'chat') {
          Navigator.push(context, MaterialPageRoute(builder: (_) => OnlineChatPage(
            deliveryId: '${r['id']}', title: 'Messages · ${r['reference']}')));
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'chat', child: Text('Messages')),
        if (waiting) const PopupMenuItem(value: 'search', child: Text('Search again')),
        if (DispatchServer.mapOrNull(r['parcel'])?['phase'] == 'handed_back')
          const PopupMenuItem(value: 'returned', child: Text('Sender confirmed the return')),
        if (canTakeBack) const PopupMenuItem(value: 'back', child: Text('Take back from rider')),
        if (DispatchGroups.paymentToConfirm(r))
          const PopupMenuItem(value: 'pay', child: Text('Confirm payment received (test)')),
        const PopupMenuItem(value: 'cancel', child: Text('Cancel booking')),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final board = DispatchBoard.instance;
    final state = '${r['search_state']}';
    final trip = DispatchServer.mapOrNull(r['trip']);
    final fee = trip == null ? r['fee_gmd'] : DispatchServer.mapOrNull(r['parcel'])?['leg_fee_gmd'];
    final open = DispatchGroups.open(r);
    final paid = '${r['payment_status'] ?? ''}' == 'paid';
    final method = '${r['payment_method'] ?? ''}';
    return Card(clipBehavior: Clip.antiAlias, child: InkWell(onTap: () => Navigator.push(context, MaterialPageRoute<void>(
      builder: (_) => DispatchBookingPage(r: r))), child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${r['sender_name']} → ${r['recipient_name']}',
            style: const TextStyle(fontWeight: FontWeight.w600))),
          if (fee is num) Text(gmd(fee), style: const TextStyle(fontWeight: FontWeight.bold)),
          if (open) actions(context) else const SizedBox(width: 10),
        ]),
        Padding(
          padding: const EdgeInsets.only(right: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${r['reference']} · ${_when(r['submitted_at'])}${deskLabel(r)}', style: Theme.of(context).textTheme.bodySmall),
            if (trip != null) Text('Drop-off ${trip['stop']} of ${trip['count']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('${r['pickup_label']} → ${r['destination_label']}', maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 4),
            Text(_status(r), style: TextStyle(color: _statusColor(state), fontWeight: FontWeight.w600)),
            if (method.isNotEmpty) Text(
              '${paid ? 'Paid' : 'Not paid yet'} · $method · ${PaymentRules.label('${r['payment_timing'] ?? ''}')}'
              '${r['paid_via'] == 'dispatch_test' ? ' (confirmed by Dispatch, test)' : ''}',
              style: TextStyle(color: paid ? const Color(0xFF187344) : const Color(0xFF667085))),
            if (state == 'no_rider') Padding(
              padding: const EdgeInsets.only(top: 6),
              child: FilledButton.tonal(
                onPressed: board.busy ? null : () => board.run(context, () => DispatchServer.searchAgain('${r['id']}')),
                child: const Text('Search again'),
              ),
            ),
          ]),
        ),
      ]),
    )));
  }
}

/// One booking = one card: a trip with several drop-offs, or a normal delivery.
Widget _jobCard(List<Map<String, dynamic>> rows) => DispatchServer.mapOrNull(rows.first['trip']) == null
    ? DispatchBookingCard(r: rows.first) : DispatchTripCard(rows: rows);

/// One drop-off of a trip as a booking. A drop-off that is not in the list any more is taken from the trip itself.
Map<String, dynamic> _tripStop(List<Map<String, dynamic>> rows, Map<String, dynamic> stop) {
  for (final r in rows) {
    if ('${r['id']}' == '${stop['delivery_id']}') return r;
  }
  return {
    ...rows.first,
    'id': stop['delivery_id'], 'reference': stop['reference'], 'status': stop['status'], 'search_state': stop['status'],
    'recipient_name': stop['recipient_name'], 'destination_label': stop['label'], 'delivered_at': stop['delivered_at'],
    'trip': {...?DispatchServer.mapOrNull(rows.first['trip']), 'stop': stop['stop'], 'leg_fee_gmd': stop['leg_fee_gmd']},
    'parcel': stop,
    'cancelled': null, 'cancelled_at': null, 'customer_rating': null, 'rating_comment': null, 'earned_gmd': null,
  };
}

void _openBooking(BuildContext context, Map<String, dynamic> r) => Navigator.push(context,
  MaterialPageRoute<void>(builder: (_) => DispatchBookingPage(r: r)));

/// A trip with several drop-offs: one card with the total, the payment and the status of every drop-off.
/// Tap a drop-off for its details.
class DispatchTripCard extends StatelessWidget {
  const DispatchTripCard({super.key, required this.rows});
  /// The drop-offs of this trip that are in the list, in order.
  final List<Map<String, dynamic>> rows;

  @override
  Widget build(BuildContext context) {
    final board = DispatchBoard.instance;
    final trip = DispatchServer.mapOrNull(rows.first['trip']) ?? const <String, dynamic>{};
    final stops = DispatchServer.listOf(trip['stops']);
    final all = [for (final s in stops) _tripStop(rows, s)];
    if (all.isEmpty) return const SizedBox.shrink();
    final lead = all.first;
    final open = all.where(DispatchGroups.open).toList();
    // The drop-off the rider works on now; otherwise the first one that still needs something.
    final current = open.where((r) => '${r['id']}' == '${trip['current_id']}').toList();
    final now = current.isNotEmpty ? current.first : open.isNotEmpty ? open.first : lead;
    final state = '${now['search_state']}';
    final waiting = const ['no_rider', 'searching', 'scheduled'].contains(state);
    final beforePickup = DispatchGroups.waiting(now) || state == 'assigned' || state == 'heading_to_pickup';
    final canTakeBack = state == 'assigned' || state == 'heading_to_pickup';
    int count(String s) => all.where((r) => '${r['status']}' == s).length;
    final delivered = count('delivered'), returned = count('returned'), cancelled = count('cancelled');
    final status = beforePickup || cancelled == all.length ? _status(beforePickup ? now : lead)
        : open.isNotEmpty ? 'Drop-off ${DispatchServer.mapOrNull(now['parcel'])?['stop'] ?? ''}: ${_status(now)}'
        : 'Finished${lead['rider_name'] == null ? '' : ' · ${lead['rider_name']}'}';
    final summary = [
      '$delivered of ${all.length} delivered',
      if (returned > 0) '$returned returned',
      if (cancelled > 0) '$cancelled cancelled',
    ].join(' · ');
    final paid = '${lead['payment_status'] ?? ''}' == 'paid';
    final method = '${lead['payment_method'] ?? ''}';
    final total = (trip['total_gmd'] as num?) ?? 0;
    String who(Map<String, dynamic> r) => '${DispatchServer.mapOrNull(r['parcel'])?['stop'] ?? ''} (${r['recipient_name'] ?? ''})';
    void searchAgain() => board.run(context, () => DispatchServer.searchAgain('${lead['id']}'));

    return Card(clipBehavior: Clip.antiAlias, child: InkWell(onTap: () => _openBooking(context, now), child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${lead['sender_name']} → ${all.length} drop-offs', style: const TextStyle(fontWeight: FontWeight.w600))),
          Text(gmd(total), style: const TextStyle(fontWeight: FontWeight.bold)),
          if (open.isNotEmpty) PopupMenuButton<VoidCallback>(
            enabled: !board.busy,
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(value: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => OnlineChatPage(
                deliveryId: '${now['id']}', title: 'Messages · ${now['reference']}'))), child: const Text('Messages')),
              if (waiting) PopupMenuItem(value: searchAgain, child: const Text('Search again')),
              for (final r in open) if (DispatchServer.mapOrNull(r['parcel'])?['phase'] == 'handed_back')
                PopupMenuItem(value: () => DispatchBookingCard(r: r)._confirmReturn(context),
                  child: Text('Sender confirmed the return of ${who(r)}')),
              if (canTakeBack) PopupMenuItem(value: () => DispatchBookingCard(r: lead)._takeBack(context),
                child: const Text('Take back from rider')),
              if (DispatchGroups.paymentToConfirm(lead)) PopupMenuItem(
                value: () => board.run(context, () => DispatchServer.confirmPayment('${lead['id']}')),
                child: const Text('Confirm payment received (test)')),
              if (beforePickup) PopupMenuItem(value: () => DispatchBookingCard(r: lead)._cancel(context),
                child: const Text('Cancel the whole trip'))
              else for (final r in open) PopupMenuItem(value: () => DispatchBookingCard(r: r)._cancel(context),
                child: Text('Cancel drop-off ${who(r)}')),
            ],
          ) else const SizedBox(width: 10),
        ]),
        Padding(padding: const EdgeInsets.only(right: 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${lead['reference']} · ${_when(lead['submitted_at'])}${deskLabel(lead)}', style: Theme.of(context).textTheme.bodySmall),
          Text('From ${lead['pickup_label'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 4),
          Text(status, style: TextStyle(color: _statusColor(open.isEmpty && delivered > 0 ? 'delivered' : state), fontWeight: FontWeight.w600)),
          if (!beforePickup && cancelled < all.length) Text(summary, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (method.isNotEmpty) Text(
            '${paid ? 'Paid' : 'Not paid yet'} · $method · ${PaymentRules.label('${lead['payment_timing'] ?? ''}')}'
            '${lead['paid_via'] == 'dispatch_test' ? ' (confirmed by Dispatch, test)' : ''}',
            style: TextStyle(color: paid ? const Color(0xFF187344) : const Color(0xFF667085))),
          StopsList(stops: stops, onTap: (s) => _openBooking(context, _tripStop(rows, s))),
          // One drop-off cancelled on its own: by whom and why.
          if (cancelled < all.length) for (final r in all) if (r['cancelled'] != null)
            Text('Drop-off ${who(r)}: ${cancelledText(r)}', style: const TextStyle(color: Color(0xFF667085))),
          if (state == 'no_rider') Padding(padding: const EdgeInsets.only(top: 6), child: FilledButton.tonal(
            onPressed: board.busy ? null : searchAgain, child: const Text('Search again'))),
        ])),
      ]),
    )));
  }
}

/// One booking with all its details: people, times, money, reason and proof photo.
class DispatchBookingPage extends StatelessWidget {
  const DispatchBookingPage({super.key, required this.r});
  final Map<String, dynamic> r;

  static Widget _person(BuildContext context, IconData icon, String title, Object? phones, String place, [String note = '']) {
    final list = (phones is List ? phones : [phones]).map((e) => '${e ?? ''}'.trim()).where((e) => e.isNotEmpty && e != 'null').toList();
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (place.isNotEmpty) Text(place),
        if (note.isNotEmpty && note != 'null') ...[Text('Note: $note'), TranslateLink(note)],
        for (final number in list) Text(number),
      ]),
      trailing: list.isEmpty ? null : IconButton(tooltip: 'Call ${list.first}', icon: const Icon(Icons.call),
        onPressed: () => launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(list.first)))),
    );
  }

  @override
  Widget build(BuildContext context) => _BoardView(builder: (context, board) {
    // The newest version while it is on the live board.
    final live = board.deliveries.where((x) => x['id'] == r['id']).toList();
    final b = live.isEmpty ? r : live.first;
    final parcel = DispatchServer.mapOrNull(b['parcel']) ?? const <String, dynamic>{};
    final trip = DispatchServer.mapOrNull(b['trip']);
    final fee = (trip == null ? b['fee_gmd'] : parcel['leg_fee_gmd']) as num?;
    final owes = (parcel['owes_gmd'] as num?) ?? 0;
    final photo = '${parcel['delivery_photo_path'] ?? ''}';
    final times = <(String, Object?)>[
      ('Booked', b['submitted_at']), ('Scheduled for', b['scheduled_for']), ('Paid', b['paid_at']),
      ('Accepted by a rider', b['accepted_at']), ('Rider on the way to the pickup', b['heading_at']),
      ('Rider at the pickup', b['arrived_pickup_at']), ('Package collected', b['collected_at']),
      ('Rider at the drop-off', parcel['arrived_at']), ('Receiver not available', parcel['not_available_at']),
      ('Return started', parcel['return_started_at']), ('Given back to the sender', parcel['handed_back_at']),
      ('Return confirmed', parcel['returned_at']), ('Delivered', b['delivered_at']), ('Cancelled', b['cancelled_at']),
    ];
    Widget heading(String text) => Padding(padding: const EdgeInsets.fromLTRB(0, 16, 0, 4),
      child: Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)));
    Widget line(String a, String c) => Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Text(a)), const SizedBox(width: 12),
        Flexible(child: Text(c, textAlign: TextAlign.end, style: const TextStyle(fontWeight: FontWeight.w600)))]));
    return Scaffold(
      appBar: AppBar(title: Text('${b['reference']}'), actions: [
        if (DispatchGroups.open(b)) DispatchBookingCard(r: b).actions(context),
      ]),
      body: RefreshIndicator(onRefresh: board.refresh, child: ListView(padding: const EdgeInsets.all(16), children: [
        Text(_status(b), style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: _statusColor('${b['search_state']}'))),
        if (trip != null) Text('Drop-off ${trip['stop']} of ${trip['count']} · whole trip ${gmd((trip['total_gmd'] as num?) ?? 0)}'),
        if (DispatchBookingCard(r: b).canSearch) Padding(padding: const EdgeInsets.only(top: 10), child: FilledButton.icon(
          onPressed: board.busy ? null : () => DispatchBookingCard(r: b).searchAgain(context),
          icon: const Icon(Icons.search), label: const Text('Search again'))),
        if (trip != null) ...[
          heading('All drop-offs of this trip'),
          StopsList(stops: DispatchServer.listOf(trip['stops']), onTap: (s) {
            if ('${s['delivery_id']}' == '${b['id']}') return;
            final family = board.deliveries.where((x) => DispatchServer.mapOrNull(x['trip'])?['trip_id'] == trip['trip_id']).toList();
            Navigator.pushReplacement(context, MaterialPageRoute<void>(
              builder: (_) => DispatchBookingPage(r: _tripStop([...family, b], s))));
          }),
        ],
        heading('People'),
        _person(context, Icons.radio_button_checked, 'Sender: ${b['sender_name'] ?? ''}', b['sender_phones'], '${b['pickup_label'] ?? ''}', '${b['pickup_landmarks'] ?? ''}'),
        _person(context, Icons.place, 'Receiver: ${b['recipient_name'] ?? ''}', parcel['recipient_phones'], '${b['destination_label'] ?? ''}', '${parcel['landmarks'] ?? ''}'),
        if (b['rider_name'] != null) _person(context, Icons.two_wheeler, 'Rider: ${b['rider_name']}', b['rider_phone'], ''),
        if (DispatchGroups.active(b)) Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(
          onPressed: () {
            final on = board.riders.where((x) => x['name'] == b['rider_name'] && x['state'] == 'on_delivery').toList();
            Navigator.push(context, MaterialPageRoute<void>(
              builder: (_) => DispatchLiveMapPage(riderId: on.length == 1 ? '${on.first['user_id']}' : null)));
          },
          icon: const Icon(Icons.map_outlined), label: const Text('Show the rider on the live map'))),
        if (DispatchServer.mapOrNull(b['food']) case final f?) ...[
          heading('Food'),
          line('Restaurant', '${f['restaurant']} · ${f['state']}'),
          for (final i in DispatchServer.listOf(f['items'])) line('${i['n']} ×', '${i['name']}${i['extras'] is List && (i['extras'] as List).isNotEmpty ? ' + ${(i['extras'] as List).join(', ')}' : ''}'),
          line('Food price', gmd((f['food_gmd'] as num?) ?? 0)),
        ],
        heading('Money'),
        if (fee != null) line(trip == null ? 'Price' : 'Part of this drop-off', gmd(fee)),
        line('Payment', '${b['payment_method'] ?? ''} · ${b['payment_status'] == 'paid' ? 'Paid' : 'Not paid'}'),
        if (parcel['second_try'] == true) line('Second try', '${gmd((parcel['retry_fee_gmd'] as num?) ?? 0)} · '
            '${parcel['retry_paid'] == true ? 'Paid' : 'Not paid'}'),
        if (Goods.of(parcel) case final g?) line('Goods', 'Rider pays ${gmd(g.amount)} at the shop · '
            '${g.sendFirst ? 'the customer sends it first' : 'the customer pays it back in cash'}'),
        if (Goods.of(parcel) case final g? when !g.sendFirst && b['collected_at'] != null)
          GoodsDebtBox(deliveryId: '${b['id']}', goods: g, unpaid: parcel['goods_unpaid_at'] != null, settled: parcel['goods_settled_at'] != null),
        if (b['earned_gmd'] is num) line('Rider earns', gmd(b['earned_gmd'] as num)),
        if (owes > 0) line('Sender still owes', gmd(owes)),
        heading('Times'),
        for (final (label, at) in times) if (at != null) line(label, _when(at)),
        if (b['customer_rating'] is num) ...[
          heading('Rating'),
          Text('${'★' * (b['customer_rating'] as num).toInt()} ${b['rating_comment'] ?? ''}'),
        ],
        if (photo.isNotEmpty) ...[heading('Proof photo'), DeliveryPhotoView(key: ValueKey(photo), path: photo)],
        const SizedBox(height: 16),
        if (DispatchGroups.open(b)) OutlinedButton.icon(
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => OnlineChatPage(
            deliveryId: '${b['id']}', title: 'Messages · ${b['reference']}'))),
          icon: const Icon(Icons.chat_bubble_outline), label: const Text('Messages')),
      ])),
    );
  });
}

/// A list of bookings that updates while they are on the live board (used by Statistics).
class DispatchBookingList extends StatelessWidget {
  const DispatchBookingList({super.key, required this.rows, this.header = const [], this.wholeTrips = false});
  final List<Map<String, dynamic>> rows;
  final List<Widget> header;
  /// Every row stands for a whole booking (not for one parcel): show trips as one card.
  final bool wholeTrips;

  Widget _card(Map<String, dynamic> r, Map<String, Map<String, dynamic>> live) {
    final now = live['${r['id']}'] ?? r;
    final trip = DispatchServer.mapOrNull(now['trip']);
    final stops = DispatchServer.listOf(trip?['stops']);
    // A trip that was cancelled as a whole counts once, so it is one card too.
    if (stops.isEmpty || !(wholeTrips || stops.every((s) => s['status'] == 'cancelled'))) return DispatchBookingCard(r: now);
    return DispatchTripCard(rows: [for (final s in stops) if (live['${s['delivery_id']}'] case final x?) x
      else if ('${s['delivery_id']}' == '${now['id']}') now]);
  }

  @override
  Widget build(BuildContext context) => _BoardView(builder: (context, board) {
    final live = {for (final x in board.deliveries) '${x['id']}': x};
    return ListView(padding: const EdgeInsets.all(12), children: [
      ...header,
      for (final r in rows) _card(r, live),
    ]);
  });
}

/// Riders who are online now.
class _RidersOnlinePage extends StatelessWidget {
  const _RidersOnlinePage();
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Riders online')),
    body: _BoardView(builder: (context, board) => _boardList(board,
      [for (final r in board.riders) if (r['online'] == true) DispatchRiderCard(r: r)], 'No rider is online right now.')),
  );
}

/// One rider: online state, current delivery and today's offers.
class DispatchRiderCard extends StatelessWidget {
  const DispatchRiderCard({super.key, required this.r, this.open = true});
  final Map<String, dynamic> r;
  /// Tap opens the page of the rider.
  final bool open;

  bool get _waiting => r['documents_waiting'] is num && (r['documents_waiting'] as num) > 0;

  String get _state {
    final ref = '${r['current_reference'] ?? ''}';
    final seen = (r['seconds_since_seen'] as num?)?.toInt();
    switch ('${r['state']}') {
      case 'available':
        return 'Available';
      case 'offer':
        return 'Answering an offer${ref.isEmpty ? '' : ' · $ref'}';
      case 'on_delivery':
        return 'On a delivery${ref.isEmpty ? '' : ' · $ref'}';
      case 'no_signal':
        return 'Online, but no signal for ${seen == null ? 'a while' : '${seen ~/ 60} min'}';
      case 'suspended':
        return 'Suspended';
      default:
        return 'Offline';
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = '${r['state']}';
    final color = switch (state) {
      'available' => const Color(0xFF187344),
      'offer' || 'on_delivery' => const Color(0xFF1656A0),
      'no_signal' => const Color(0xFFB54708),
      _ => const Color(0xFF667085),
    };
    final phone = '${r['phone'] ?? ''}';
    return Card(child: ListTile(
      onTap: !open ? null : () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => DispatchRiderPage(rider: r))),
      trailing: open ? const Icon(Icons.chevron_right) : null,
      // The face, with the vehicle in the colour of the state.
      leading: SizedBox(width: open ? 52 : 76, height: open ? 52 : 76, child: Stack(children: [
        RiderFace(photo: '${r['photo_url'] ?? ''}', size: open ? 50 : 72, tap: !open),
        Positioned(right: 0, bottom: 0, child: CircleAvatar(radius: open ? 10 : 13,
          backgroundColor: state == 'suspended' ? const Color(0xFFB42318) : color,
          child: Icon(r['vehicle'] == 'bicycle' ? Icons.pedal_bike : Icons.two_wheeler, size: open ? 13 : 17, color: Colors.white))),
      ])),
      title: Text('${r['name'] ?? 'Rider'}', style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text('${_waiting ? '● New photo or document to check\n' : ''}'
          '$_state${r['avg_rating'] is num ? ' · ★ ${r['avg_rating']} (${r['ratings']})' : ''}\n'
          'Today: ${r['offered_today'] ?? 0} offered · ${r['accepted_today'] ?? 0} accepted · '
          '${r['declined_today'] ?? 0} declined · ${r['missed_today'] ?? 0} missed'
          '${phone.isEmpty ? '' : '\n$phone'}'),
      isThreeLine: true,
    ));
  }
}

Widget _boardList(DispatchBoard board, List<Widget> cards, String empty) => RefreshIndicator(
  onRefresh: board.refresh,
  child: ListView(padding: const EdgeInsets.all(12), children: [
    if (board.error != null) Padding(
      padding: const EdgeInsets.all(12),
      child: Text(board.error!, style: const TextStyle(color: Color(0xFFB42318))),
    ),
    if (board.data == null && board.error == null)
      const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
    if (board.data != null && cards.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(empty)),
    ...cards,
  ]),
);

/// A pushed list of bookings (from an Overview card).
class _BookingListPage extends StatelessWidget {
  const _BookingListPage({required this.title, required this.filter});
  final String title;
  final bool Function(List<Map<String, dynamic>>) filter;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: _BoardView(builder: (context, board) => _boardList(board,
      [for (final j in DispatchGroups.jobs(board.deliveries).where(filter)) _jobCard(j)], 'Nothing here right now.')),
  );
}

// ---------------------------------------------------------------------------
// Tabs

/// Overview: coloured cards with what needs attention now. Tap a card for the list.
class DispatchOverviewTab extends StatelessWidget {
  const DispatchOverviewTab({super.key, this.header});

  /// Greeting shown at the top (e.g. "Hello, Muhammed").
  final Widget? header;

  @override
  Widget build(BuildContext context) => _BoardView(builder: (context, board) {
    // A trip with several drop-offs is one booking, so it counts once.
    final d = DispatchGroups.jobs(board.deliveries);
    void open(String title, bool Function(List<Map<String, dynamic>>) filter) => Navigator.push(context,
      MaterialPageRoute(builder: (_) => _BookingListPage(title: title, filter: filter)));
    bool noRider(List<Map<String, dynamic>> j) => j.any((r) => DispatchGroups.state(r) == 'no_rider');
    bool unpaid(List<Map<String, dynamic>> j) => j.any((r) => DispatchGroups.state(r) == 'awaiting_payment');
    bool searching(List<Map<String, dynamic>> j) => DispatchGroups.jobWaiting(j) && !noRider(j) && !unpaid(j);
    // Finished, with at least one parcel delivered today (until then the trip is under Active deliveries).
    bool completedToday(List<Map<String, dynamic>> j) => DispatchGroups.jobDone(j) &&
        j.any((r) => DispatchGroups.state(r) == 'delivered' && DispatchGroups.today(r['delivered_at']));
    bool cancelledToday(List<Map<String, dynamic>> j) =>
        j.any((r) => DispatchGroups.state(r) == 'cancelled' && DispatchGroups.today(r['cancelled_at']));
    bool returnedToday(List<Map<String, dynamic>> j) => j.any((r) =>
        DispatchGroups.state(r) == 'returned' && DispatchGroups.today(DispatchServer.mapOrNull(r['parcel'])?['returned_at']));
    final online = board.riders.where((r) => r['online'] == true).length;
    return DispatchCountsBuilder(builder: (context, count) => RefreshIndicator(
      onRefresh: () => Future.wait([board.refresh(), DispatchCounts.load()]),
      child: ListView(padding: const EdgeInsets.all(16), children: [
        if (header != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: header!),
        if (board.error != null) Text(board.error!, style: const TextStyle(color: Color(0xFFB42318))),
        if (board.data == null && board.error == null) const LinearProgressIndicator(),
        const ClosedNotice(rider: true),
        const BookForCustomerButton(),
        const DispatchHeading('To do now'),
        DispatchToDo(count: count, bookings: [
          if (d.any(noRider)) ToDoItem(Icons.search_off,
            d.where(noRider).length == 1 ? '1 booking has no rider' : '${d.where(noRider).length} bookings have no rider',
            () => open('No rider found', noRider)),
          if (d.any(DispatchGroups.jobPaymentToConfirm)) ToDoItem(Icons.payments_outlined,
            d.where(DispatchGroups.jobPaymentToConfirm).length == 1 ? '1 payment to confirm'
                : '${d.where(DispatchGroups.jobPaymentToConfirm).length} payments to confirm',
            () => open('Payments to confirm', DispatchGroups.jobPaymentToConfirm)),
        ]),
        const Padding(padding: EdgeInsets.only(top: 18, bottom: 8), child: InfoHeading('Right now',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          info: 'Live from the server, refreshed every 8 seconds. Tap a card to see its bookings. '
              'A trip with several drop-offs counts as one booking here; Statistics counts every package.')),
        StatGrid(tiles: [
          StatTile(label: 'Looking for a rider', value: '${d.where(searching).length}', icon: Icons.search,
            colors: StatColors.yellow, onTap: () => open('Looking for a rider', searching)),
          StatTile(label: 'No rider found', value: '${d.where(noRider).length}', icon: Icons.search_off,
            colors: StatColors.orange, onTap: () => open('No rider found', noRider)),
          StatTile(label: 'Active deliveries', value: '${d.where(DispatchGroups.jobActive).length}',
            icon: Icons.local_shipping_outlined, colors: StatColors.blue,
            onTap: () => open('Active deliveries', DispatchGroups.jobActive)),
          StatTile(label: 'Riders online', value: '$online', icon: Icons.two_wheeler, colors: StatColors.teal,
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const _RidersOnlinePage()))),
        ]),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          onPressed: () => openDispatchPage(context, const DispatchLiveMapPage()),
          icon: const Icon(Icons.map_outlined), label: const Text('Live map of the riders')),
        const DispatchHeading('Today'),
        StatGrid(tiles: [
          StatTile(label: 'Completed', value: '${d.where(completedToday).length}',
            icon: Icons.check_circle_outline, colors: StatColors.green, onTap: () => open('Completed today', completedToday)),
          StatTile(label: 'Cancelled', value: '${d.where(cancelledToday).length}', icon: Icons.cancel_outlined,
            colors: StatColors.orange, onTap: () => open('Cancelled today', cancelledToday)),
          StatTile(label: 'Returned', value: '${d.where(returnedToday).length}', icon: Icons.assignment_return_outlined,
            colors: StatColors.red, onTap: () => open('Returned today', returnedToday)),
          StatTile(label: 'Website sign-ups', value: '${count('signups_today')}', icon: Icons.notifications_active_outlined,
            colors: StatColors.blue, onTap: () => openDispatchPage(context, const SignupsPage(initialTab: 1))),
        ]),
        const DispatchHeading('All pages'),
        DispatchMenu(count: count),
      ]),
    ));
  });
}

/// Bookings: Waiting · Active · Done.
class DispatchBookingsTab extends StatelessWidget {
  const DispatchBookingsTab({super.key});

  @override
  Widget build(BuildContext context) => _BoardView(builder: (context, board) {
    final d = DispatchGroups.jobs(board.deliveries);
    Widget list(bool Function(List<Map<String, dynamic>>) filter, String empty) =>
        _boardList(board, [for (final j in d.where(filter)) _jobCard(j)], empty);
    return DefaultTabController(
      length: 3,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TabBar(tabs: [
          Tab(text: 'Waiting (${d.where(DispatchGroups.jobWaiting).length})'),
          Tab(text: 'Active (${d.where(DispatchGroups.jobActive).length})'),
          Tab(text: 'Done (${d.where(DispatchGroups.jobDone).length})'),
        ]),
        Expanded(child: TabBarView(children: [
          list(DispatchGroups.jobWaiting, 'No booking is waiting for a rider.'),
          list(DispatchGroups.jobActive, 'No active deliveries.'),
          list(DispatchGroups.jobDone, 'No delivered or cancelled bookings yet.'),
        ])),
      ]),
    );
  });
}

/// Riders: online first.
class DispatchRidersTab extends StatelessWidget {
  const DispatchRidersTab({super.key});

  @override
  Widget build(BuildContext context) => _BoardView(builder: (context, board) =>
    _boardList(board, [
      if (board.riders.any((r) => r['documents_waiting'] is num && (r['documents_waiting'] as num) > 0)) Card(color: const Color(0xFFFFF1B8),
        child: ListTile(leading: const Icon(Icons.badge_outlined, color: Color(0xFF806000)),
          title: const Text('A rider sent a new photo or document', style: TextStyle(color: Color(0xFF3D2E00), fontWeight: FontWeight.w600)),
          trailing: const Icon(Icons.chevron_right, color: Color(0xFF806000)),
          onTap: () async {
            await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const DispatchDocumentsPage()));
            await board.refresh();
          })),
      for (final r in board.riders) DispatchRiderCard(r: r)], 'No approved riders yet.'));
}

/// Dispatch as a separate page (accounts that are also customers).
class OnlineBookingsPage extends StatelessWidget {
  const OnlineBookingsPage({super.key});

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 4,
    child: Scaffold(
      appBar: AppBar(
        title: const BrandTitle(suffix: 'Dispatch'),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh),
            onPressed: () => DispatchBoard.instance.refresh()),
        ],
        bottom: const TabBar(isScrollable: true, tabAlignment: TabAlignment.start,
          tabs: [Tab(text: 'Overview'), Tab(text: 'Bookings'), Tab(text: 'Riders'), Tab(text: 'Money')]),
      ),
      body: const TabBarView(children: [DispatchOverviewTab(), DispatchBookingsTab(), DispatchPeopleTab(), DispatchMoneyTab()]),
    ),
  );
}
