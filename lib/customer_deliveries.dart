import 'payment_choice.dart';
import 'i18n/material.dart';
import 'package:latlong2/latlong.dart';

import 'delivery_chat.dart';
import 'dispatch_service.dart';
import 'finance_service.dart';
import 'finance_widgets.dart';
import 'local_request_service.dart';
import 'supabase/delivery_server.dart';
import 'online_status_line.dart';
import 'online_delivery_sync.dart';
import 'online_chat_page.dart';
import 'supabase/dispatch_server.dart';
import 'delivery_handover.dart';
import 'fare_adjustment.dart';
import 'pricing.dart';
import 'photo_capture.dart';
import 'pay_online_card.dart';
import 'reason_dialog.dart';
import 'trip_booking.dart';
import 'shared_tracking.dart';
import 'trip_stops.dart';
import 'service_hours.dart';

/// Customer view of delivery requests saved on this phone.
class MyDeliveriesPage extends StatefulWidget {
  const MyDeliveriesPage({super.key, this.openReference, this.embedded = false, this.desk = false});
  /// Dispatch: only the bookings made for customers. Otherwise only the person's own deliveries.
  final bool desk;
  /// When set (e.g. from a notification), that delivery opens straight away.
  final String? openReference;
  /// True when shown as a tab of the home screen (no back arrow).
  final bool embedded;
  @override
  State<MyDeliveriesPage> createState() => _MyDeliveriesPageState();
}

class _MyDeliveriesPageState extends State<MyDeliveriesPage> {
  List<Map<String, dynamic>>? records;

  @override
  void initState() {
    super.initState();
    LocalRequestService.changes.addListener(_load);
    OnlineDeliverySync.restoring.addListener(_restoring);
    _load();
    // Deliveries of this account that are not on this phone yet.
    WidgetsBinding.instance.addPostFrameCallback((_) => OnlineDeliverySync.restoreIfOld());
  }

  @override
  void dispose() {
    LocalRequestService.changes.removeListener(_load);
    OnlineDeliverySync.restoring.removeListener(_restoring);
    super.dispose();
  }

  void _restoring() { if (mounted) setState(() {}); }

  bool _openedRequested = false;

  Future<void> _load() async {
    final all = (await LocalRequestService.recent()).where(DeliveryServer.isMine)
        .where((r) => DeliveryServer.isDesk(r) == widget.desk).toList();
    if (!mounted) return;
    setState(() => records = all);
    final wanted = widget.openReference;
    if (wanted != null && !_openedRequested) {
      _openedRequested = true;
      final match = all.where((r) => r['reference'] == wanted).toList();
      if (match.isNotEmpty) _open(match.first);
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  /// Runs [action]; true when it worked.
  Future<bool> _run(Future<void> Function() action, String done) async {
    try {
      await action();
      if (mounted) _snack(done);
      return true;
    } catch (e) {
      if (mounted) _snack(DispatchServer.friendly(e));
      return false;
    }
  }

  /// All drop-offs of the same trip (just this one for a normal delivery).
  List<Map<String, dynamic>> _sameTrip(Map<String, dynamic> r) => !TripRules.isTrip(r) ? [r]
      : [for (final x in records ?? const <Map<String, dynamic>>[]) if (x['tripId'] == r['tripId']) x];

  Future<void> _cancel(Map<String, dynamic> r) async {
    // Like Bolt: a gentle warning when the rider is already waiting at the pickup (still free).
    final serverId = r['serverId'];
    if (serverId != null) {
      try {
        final w = await DispatchServer.waiting('$serverId');
        if (w['arrived_pickup_at'] != null && mounted) {
          final go = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
            title: const Text('Your rider is already waiting for you'),
            content: const Text('The rider is at the pickup now. Cancelling is still free, '
                'but the rider has made the trip for nothing.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d), child: const Text("Don't cancel")),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Cancel anyway')),
            ],
          ));
          if (go != true || !mounted) return;
        }
      } catch (_) {/* no warning if the server cannot be reached */}
    }
    if (!mounted) return;
    final reason = await showDialog<String>(context: context, builder: (dialogContext) => ReasonDialog(
      title: 'Why are you cancelling?', options: ReasonDialog.customerCancel,
      confirm: TripRules.isTrip(r) ? 'Cancel the trip' : 'Cancel delivery',
      back: TripRules.isTrip(r) ? 'Keep the trip' : 'Keep delivery',
      note: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (TripRules.isTrip(r)) Text('This cancels the whole trip: all ${TripRules.count(r)} drop-offs.',
          style: const TextStyle(fontWeight: FontWeight.bold)),
        Text('Free until the rider collects the package. Any payment already made is refunded.',
          style: Theme.of(dialogContext).textTheme.bodySmall),
      ]),
    ));
    if (reason == null || !mounted) return;
    await _run(() async {
      final serverId = r['serverId'];
      if (serverId != null) {
        // Online booking: the server cancels it and frees the rider first.
        try {
          await DispatchServer.customerCancel('$serverId', reason);
        } catch (e) {
          throw StateError(DispatchServer.friendly(e));
        }
      }
      for (final x in _sameTrip(r)) {
        if (TripRules.isTrip(r) && _finished(x)) continue;
        try {
          await DispatchService.cancelByCustomer('${x['reference']}', reason);
        } on StateError {
          if (!TripRules.isTrip(r)) rethrow; // trip: the server has cancelled it already
        }
      }
    }, TripRules.isTrip(r) ? 'Trip cancelled.' : 'Delivery cancelled.');
  }

  Future<void> _changePayment(Map<String, dynamic> r) async {
    var method = PaymentRules.method(r);
    var timing = PaymentRules.timing(r);
    // Older bookings could pay online at pickup or drop-off; online now always means "Pay now".
    if (method != 'Cash' && method.isNotEmpty) timing = 'Pay now';
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, update) {
        final problem = PaymentActions.changeProblem(r, method, timing);
        return AlertDialog(
          title: const Text('Change payment'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('You can change this any time until it is paid.'),
            const SizedBox(height: 12),
            PaymentChoice(
              method: method, timing: timing, trip: TripRules.isTrip(r), collected: DispatchService.stageOf(r) >= 3,
              onChanged: (m, t) => update(() { method = m; timing = t; }),
            ),
            if (problem != null && problem != 'Nothing has changed.') Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(problem, style: TextStyle(color: Theme.of(dialogContext).colorScheme.error)),
            ),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: problem == null && PaymentChoice.complete(method, timing)
                ? () => Navigator.pop(dialogContext, true) : null,
              child: Text(method == 'Cash' ? 'Save change' : 'Save and pay now')),
          ],
        );
      },
    ));
    if (saved != true || !mounted) return;
    final changed = await _run(() async {
      // Online booking: the server is the record (the rider is told straight away).
      if (OnlineDeliverySync.isOnline(r) && r['serverId'] != null) {
        await DispatchServer.changePayment('${r['serverId']}', method, timing);
      }
      try {
        for (final x in _sameTrip(r)) {
          await PaymentActions.changePaymentChoice('${x['reference']}', method, timing);
        }
      } catch (_) {
        if (!OnlineDeliverySync.isOnline(r)) rethrow; // online: the server change is what counts
      }
    }, 'Payment changed to ${PaymentChoice.title(method)}${method == 'Cash' ? ' · ${PaymentRules.label(timing)}' : ''}. Your rider has been told.');
    // Mobile money / Bank Card: open the payment page straight away.
    if (changed && method != 'Cash' && OnlineDeliverySync.isOnline(r) && r['serverId'] != null && mounted) {
      await OnlinePay.open(context, '${r['serverId']}');
    }
  }

  Future<void> _reportProblem(Map<String, dynamic> r) async {
    final details = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Report a payment problem'),
      content: TextField(controller: details, minLines: 1, maxLines: 5, maxLength: 300,
        decoration: const InputDecoration(labelText: 'What is wrong?', hintText: 'e.g. It says paid in cash, but I have not paid yet',
          border: OutlineInputBorder())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Send to Dispatch')),
      ],
    ));
    if (ok != true || !mounted) return;
    await _run(() => PaymentActions.reportPaymentProblem('${r['reference']}', details.text), 'Sent. SmileYobu Dispatch will look into it.');
  }

  static const _goodTags = ['On time', 'Friendly', 'Careful with the package', 'Good communication'];
  static const _badTags = ['Late', 'Rude', 'Package damaged', 'Asked for extra money', "Didn't follow directions"];

  Future<void> _rate(Map<String, dynamic> r, int stars) async {
    final comment = TextEditingController();
    final rider = '${r['assignedRiderName'] ?? r['serverRiderName'] ?? 'your rider'}';
    var chosen = stars;
    final tags = <String>{};
    final confirmed = await showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, update) {
        final options = chosen >= 4 ? _goodTags : _badTags;
        return AlertDialog(
          title: Text('How was your delivery with $rider?'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (var i = 1; i <= 5; i++) IconButton(
                iconSize: 36, visualDensity: VisualDensity.compact,
                icon: Icon(i <= chosen ? Icons.star : Icons.star_border, color: const Color(0xFFF59E0B)),
                onPressed: () => update(() { if ((i >= 4) != (chosen >= 4)) tags.clear(); chosen = i; }),
              ),
            ]),
            const SizedBox(height: 8),
            Text(chosen >= 4 ? 'What went well?' : 'What went wrong?', style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 4, children: [
              for (final t in options) FilterChip(
                label: Text(t), selected: tags.contains(t),
                onSelected: (on) => update(() => on ? tags.add(t) : tags.remove(t)),
              ),
            ]),
            const SizedBox(height: 12),
            TextField(controller: comment, maxLength: 300, minLines: 1, maxLines: 4,
              decoration: const InputDecoration(labelText: 'Anything else? (optional)', border: OutlineInputBorder())),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Submit rating')),
          ],
        );
      },
    ));
    if (confirmed != true || !mounted) return;
    final chosenTags = tags.toList();
    final text = [if (chosenTags.isNotEmpty) chosenTags.join(' · '), if (comment.text.trim().isNotEmpty) comment.text.trim()].join(' — ');
    await _run(() async {
      // Online booking: the rating is saved on the server, where the rider and Dispatch see it.
      if (OnlineDeliverySync.isOnline(r)) {
        await DispatchServer.rate('${r['serverId']}', chosen, comment.text.trim(), tags: chosenTags);
      }
      await LocalRequestService.setFields('${r['reference']}', {
      'riderRating': chosen, 'ratingComment': text, 'ratingTags': chosenTags, 'ratedAt': DateTime.now().toIso8601String(),
      }, history: 'Customer rated the rider $chosen/5');
    }, 'Thank you for your rating.');
  }

  String _trackingText(Map<String, dynamic> r) {
    final d = DispatchService.dispatchOf(r);
    final stage = DispatchService.stageOf(r);
    if (r['cancelled'] == true) {
      final refund = r['refundDueGmd'];
      final why = '${r['cancellationReason'] ?? ''}';
      return 'Cancelled.${why.startsWith('Not paid') ? ' $why.' : ''}${refund is num ? ' A refund of ${gmd(refund)} is due${r['refundedAt'] != null ? ' and has been paid' : ''}.' : ''}';
    }
    if (r['outcome'] == 'returned') {
      return 'The receiver could not be reached, so the package was returned to the sender. '
          'Returning it was free.';
    }
    if (r['returnStarted'] != null) {
      return 'The receiver could not be reached. The rider is returning the package to the sender.';
    }
    if (r['absentSince'] != null) return 'Your rider has arrived but cannot reach the receiver and is calling them now.';
    if (r['status'] == LocalRequestService.stages.last) {
      final handover = r['handover'];
      if (handover is Map && handover['type'] == 'someone_else') {
        return 'Delivered to ${handover['name']} (${handover['relationship']}), as agreed with the receiver.';
      }
      return 'Delivered by ${r['assignedRiderName'] ?? 'your rider'}.';
    }
    if (r['stageIssue'] is Map) return 'Your rider reported a problem. SmileYobu Dispatch is reviewing it.';
    if (r['offerDecision'] == 'accepted') {
      final rider = r['assignedRiderName'] ?? 'Your rider';
      return switch (stage) {
        1 => '$rider accepted your delivery and will head to the pickup shortly.',
        2 => '$rider is on the way to the pickup.',
        3 => '$rider has collected the package.',
        4 => '$rider is on the way to the destination.',
        _ => '${r['status']}',
      };
    }
    if (d == null && OnlineDeliverySync.isOnline(r)) {
      final rider = '${r['serverRiderName'] ?? ''}'.trim();
      return switch ('${r['serverSearchState'] ?? ''}') {
        'assigned' =>
          '${rider.isEmpty ? 'A rider' : rider} accepted your delivery and will head to the pickup shortly.',
        'heading_to_pickup' => '${rider.isEmpty ? 'Your rider' : rider} is on the way to the pickup.',
        'collected' => '${rider.isEmpty ? 'Your rider' : rider} has collected the package.',
        'on_the_way' => '${rider.isEmpty ? 'Your rider' : rider} is on the way to ${r['recipientName'] ?? 'the receiver'}.',
        'delivered' => 'Delivered by ${rider.isEmpty ? 'your rider' : rider}.',
        'not_available' => '${r['recipientName'] ?? 'The receiver'} was not available.',
        'returned' => 'Returned to you.',
        'no_rider' => 'No rider is available right now. SmileYobu Dispatch can see your booking and will search again.',
        // Booked for now, but paid after we had closed (SQL 077).
        'scheduled' when DispatchService.scheduledFor(r) == null => 'We look for a rider when we open at ${ServiceHours.now.value.whenOpen()}. You can cancel free of charge.',
        'scheduled' => 'Scheduled. We will find a rider about 45 minutes before the pickup.',
        'awaiting_payment' when r['foodGmd'] != null => 'Waiting for your payment. Then the restaurant starts.',
        'awaiting_payment' => 'Waiting for your payment. We look for a rider as soon as it is confirmed.',
        'awaiting_restaurant' => 'The restaurant is looking at your order.',
        'cooking' => 'Your food is being cooked. The rider comes when it is nearly ready.',
        _ => 'Finding the nearest available rider… We offer your delivery to one rider at a time.',
      };
    }
    if (d == null && r['serverId'] == null && DeliveryServer.signedIn) {
      return 'Not saved online yet. Tap Retry below so a rider can be found.';
    }
    if (d == null) return 'Saved on this phone. No rider search has been started.';
    if (d['state'] == DispatchService.scheduled) {
      return 'Scheduled for ${_when(DispatchService.scheduledFor(r))}. We will find a rider about 45 minutes before the pickup.';
    }
    if (d['state'] == DispatchService.offering) {
      return 'Finding the nearest available rider… We offer your delivery to one rider at a time.';
    }
    if (d['state'] == DispatchService.noRider) return '${d['message'] ?? 'No rider is available yet.'}';
    return '${d['message'] ?? ''}';
  }

  static const _stepLabels = <String>[
    'Request sent', 'Rider assigned', 'Rider heading to pickup',
    'Package collected', 'On the way to the receiver', 'Delivered',
  ];

  /// When each stage happened, from the delivery's history.
  static DateTime? _stageTime(Map<String, dynamic> r, int index) {
    if (index == 0) return DateTime.tryParse('${r['createdAt'] ?? ''}');
    if (index == 1 && r['acceptedAt'] != null) return DateTime.tryParse('${r['acceptedAt']}');
    final stage = LocalRequestService.stages[index];
    for (final entry in ((r['statusHistory'] as List?) ?? const []).map((e) => '$e')) {
      final parts = entry.split(' | ');
      if (parts.length >= 2 && parts.sublist(1).join(' | ').trim() == stage) return DateTime.tryParse(parts.first);
    }
    return null;
  }

  /// Every stage with a tick once completed and the time it happened.
  Widget _stageSteps(Map<String, dynamic> r, int current) {
    const green = Color(0xFF187344);
    final scheme = Theme.of(context).colorScheme;
    return Column(children: [
      for (var i = 0; i < _stepLabels.length; i++) Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Column(children: [
          Icon(i <= current ? Icons.check_circle : i == current + 1 ? Icons.radio_button_checked : Icons.radio_button_unchecked,
            size: 22, color: i <= current ? green : i == current + 1 ? scheme.primary : scheme.outline),
          if (i < _stepLabels.length - 1) Container(width: 2, height: 18, color: i < current ? green : scheme.outlineVariant),
        ]),
        const SizedBox(width: 10),
        Expanded(child: Padding(padding: const EdgeInsets.only(top: 1), child: Text(_stepLabels[i],
          style: TextStyle(fontWeight: i == current + 1 ? FontWeight.bold : FontWeight.normal,
            color: i <= current || i == current + 1 ? null : scheme.onSurfaceVariant)))),
        if (i <= current && _stageTime(r, i) != null)
          Text(DeliveryOutcomes.clock(_stageTime(r, i)!), style: Theme.of(context).textTheme.bodySmall),
      ]),
    ]);
  }

  /// The rider is somewhere else than booked and the price would go up.
  Widget _priceApproval(Map<String, dynamic> r) {
    final a = FareAdjustment.of(r)!;
    final reference = '${r['reference']}';
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(12)),
      child: DefaultTextStyle.merge(
        style: const TextStyle(color: Color(0xFF5C4400)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('PRICE CHANGE – YOUR APPROVAL IS NEEDED', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Text('The drop-off is ${a['actualKm']} km by road from the pickup, not ${a['bookedKm']} km as booked '
              '(more than the ${Pricing.toleranceKm.toStringAsFixed(Pricing.toleranceKm % 1 == 0 ? 0 : 1)} km allowed).'),
          const SizedBox(height: 6),
          Text('Booked price ${gmd(a['bookedFee'] as num)}  →  new price ${gmd(a['finalFee'] as num)}',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: OutlinedButton(
              onPressed: () => _run(() => FareAdjustment.decide(reference, approve: false),
                'Declined. The rider will deliver to the booked location.'),
              child: const Text('Decline'))),
            const SizedBox(width: 8),
            Expanded(child: FilledButton(
              onPressed: () => _run(() => FareAdjustment.decide(reference, approve: true), 'New price approved.'),
              child: const Text('Approve'))),
          ]),
          const SizedBox(height: 4),
          const Text('If you decline, the package is delivered to the booked location at the booked price.',
            style: TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }

  Widget _card(Map<String, dynamic> r) {
    final reference = '${r['reference']}';
    final d = DispatchService.dispatchOf(r);
    final cancelled = r['cancelled'] == true;
    final searching = d != null && !cancelled && r['offerDecision'] != 'accepted' && r['status'] != LocalRequestService.stages.last;
    final online = OnlineDeliverySync.isOnline(r);
    // Cancelling is only possible before the parcel is collected (online bookings: what the server says).
    final canCancel = !cancelled && r['status'] != LocalRequestService.stages.last && DispatchService.stageOf(r) < 3 &&
        (!online || const ['null', '', 'submitted', 'assigned', 'heading_to_pickup'].contains('${r['serverStatus']}'));
    // The tracking screen above already says what is happening now: never say it twice.
    final ended = _groupFinished(_group(r));
    final onScreen = online && DeliveryServer.signedIn && !ended;
    final rating = r['riderRating'];
    final deliveryPhoto = '${r['deliveryPhotoPath'] ?? ''}';
    final tracked = PaymentRules.tracked(r);
    final paid = PaymentRules.isPaid(r);
    final cash = PaymentRules.isCash(r);
    final delivered = ended && r['status'] == LocalRequestService.stages.last; // a trip: after the last stop
    final stageIndex = DispatchService.stageOf(r);
    Widget place(IconData icon, String label, String name, String address) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$label · $name', style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(address, style: Theme.of(context).textTheme.bodySmall),
        ])),
      ]),
    );
    return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (TripRules.isTrip(r)) Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(_tripSummary(_group(r)), style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
        place(Icons.radio_button_checked, 'From', '${r['senderName'] ?? 'Sender'}', '${r['pickup'] ?? ''}'),
        // The stops of a trip are listed with their status by the tracking screen.
        if (!TripRules.isTrip(r)) place(Icons.place, 'To', '${r['recipientName'] ?? 'Receiver'}', '${r['destination'] ?? ''}'),
        const SizedBox(height: 8),
        if (searching && d['state'] == DispatchService.offering) const LinearProgressIndicator(),
        const SizedBox(height: 6),
        if (!onScreen && !(TripRules.isTrip(r) && !cancelled)) Text(_trackingText(r), style: const TextStyle(fontWeight: FontWeight.w600)),
        if (FareAdjustment.isAwaiting(r)) _priceApproval(r),
        if (DispatchService.reminderPending(r)) Container(
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: const Color(0xFFE1E8FF), borderRadius: BorderRadius.circular(12)),
          child: DefaultTextStyle.merge(
            style: const TextStyle(color: Color(0xFF1B2A4A)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Your pickup is ${_when(DispatchService.scheduledFor(r))}. Still going ahead?',
                style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              const Text('If you do not answer, we go ahead as booked. Cancelling is free until the package is collected.',
                style: TextStyle(fontSize: 12)),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => _cancel(r), child: const Text('Cancel'))),
                const SizedBox(width: 8),
                Expanded(child: FilledButton(
                  onPressed: () => _run(() => DispatchService.confirmScheduled('${r['reference']}'), 'Thank you. We will find a rider shortly.'),
                  child: const Text('Yes, go ahead'))),
              ]),
            ]),
          ),
        ),
        if (r['offerDecision'] == 'accepted' && !delivered && !cancelled && r['returnStarted'] == null &&
            DeliveryOutcomes.expectedBy(r) != null)
          Text('Expected by ${DeliveryOutcomes.clock(DeliveryOutcomes.expectedBy(r)!)}'),
        if (r['offerDecision'] == 'accepted' && !cancelled && r['outcome'] != 'returned') ...[
          const SizedBox(height: 10),
          _stageSteps(r, stageIndex),
        ],
        if (searching && d['state'] == DispatchService.noRider) Padding(
          padding: const EdgeInsets.only(top: 8),
          child: OutlinedButton(
            onPressed: () => _run(() => DispatchService.startDispatch(reference), 'Searching for a rider again.'),
            child: const Text('Keep searching'),
          ),
        ),
        if (tracked && !cancelled && !TripRules.isFollower(r)) ...[
          const Divider(height: 24),
          if (FareAdjustment.of(r) != null && FareAdjustment.status(r) != FareAdjustment.declined &&
              !FareAdjustment.isAwaiting(r))
            Text('Booked price ${gmd(FareAdjustment.bookedFee(r))} · final price ${gmd(PaymentRules.fee(r))}',
              style: const TextStyle(fontWeight: FontWeight.w600)),
          Text('Total ${gmd(PaymentRules.amountDue(r))}${TripRules.isTrip(r) ? ' for all ${TripRules.count(r)} drop-offs' : ''} · ${PaymentRules.method(r)} · ${PaymentRules.timingLabel(r)}'),
          if (PaymentRules.previouslyPaid(r) > 0 && !paid)
            Text('Already paid ${gmd(PaymentRules.previouslyPaid(r))} · balance due ${gmd(PaymentRules.balanceDue(r))}',
              style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFFB45309))),
          Text('Payment: ${PaymentRules.statusLabel(r)}',
            style: TextStyle(fontWeight: FontWeight.w600, color: paid ? const Color(0xFF187344) : null)),
          if (cash && !paid) Container(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(10)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('PAY ${gmd(PaymentRules.amountDue(r))} IN CASH', style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF806000))),
              Text(PaymentRules.timing(r) == 'Pay at pickup'
                  ? 'Hand the cash to the rider when they collect the package.'
                  : 'Pay the rider at drop-off, before the package is handed over.',
                style: const TextStyle(color: Color(0xFF806000))),
            ]),
          ),
          if (paid && r['paymentProblem'] is! Map) Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _reportProblem(r),
              icon: const Icon(Icons.report_problem_outlined),
              label: const Text('Report a payment problem'),
            ),
          ),
          if (r['paymentProblem'] is Map) const Text('You reported a payment problem. SmileYobu Dispatch will contact you.'),
          // Change how/when to pay until it is paid (online bookings: on the server, rider told).
          if (PaymentRules.status(r) == PaymentRules.awaiting && !delivered && r['cancelled'] != true) Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _changePayment(r),
              icon: const Icon(Icons.swap_horiz),
              label: const Text('Change how you pay'),
            ),
          ),
          if (!cash && PaymentRules.status(r) == PaymentRules.awaiting && !OnlineDeliverySync.isOnline(r)) Padding(
            padding: const EdgeInsets.only(top: 8),
            child: FilledButton(
              onPressed: () => _run(() => PaymentActions.customerReportsElectronicPayment(reference),
                'Payment submitted. It will show as Paid once the provider confirms it.'),
              child: Text('Pay ${gmd(PaymentRules.balanceDue(r))} by ${PaymentRules.method(r)} (simulation)'),
            ),
          ),
        ],
        if (delivered && '${r['returnPhotoPath'] ?? ''}'.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text('Photo of the returned package', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          PhotoThumb(path: '${r['returnPhotoPath']}', height: 140),
        ],
        if (delivered && deliveryPhoto.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text('Proof of delivery', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          PhotoThumb(path: deliveryPhoto, height: 140),
        ],
        if (delivered && (r['assignedRiderId'] != null || OnlineDeliverySync.isOnline(r))) Padding(
          padding: const EdgeInsets.only(top: 8),
          child: rating is num
              ? Text('You rated ${r['assignedRiderName'] ?? r['serverRiderName'] ?? 'your rider'}: '
                  '${'★' * rating.toInt()}${'☆' * (5 - rating.toInt())}'
                  '${'${r['ratingComment'] ?? ''}'.isEmpty ? '' : '\n${r['ratingComment']}'}')
              : Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: const Color(0xFFFFF7E6), borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFF59E0B))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text('How was your delivery with ${r['assignedRiderName'] ?? r['serverRiderName'] ?? 'your rider'}?',
                      textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      for (var i = 1; i <= 5; i++) IconButton(
                        iconSize: 36,
                        tooltip: '$i ★',
                        icon: const Icon(Icons.star_border, color: Color(0xFFF59E0B)),
                        onPressed: () => _rate(r, i),
                      ),
                    ]),
                  ]),
                ),
        ),
        if (DeliveryServer.signedIn) Padding(
          padding: const EdgeInsets.only(top: 8),
          child: r['serverId'] != null
              ? OnlineStatusLine(key: ValueKey('online-${r['serverId']}'), deliveryId: '${r['serverId']}',
                  pickup: r['pickupLat'] is num && r['pickupLng'] is num
                      ? LatLng((r['pickupLat'] as num).toDouble(), (r['pickupLng'] as num).toDouble()) : null,
                  drop: r['dropLat'] is num && r['dropLng'] is num
                      ? LatLng((r['dropLat'] as num).toDouble(), (r['dropLng'] as num).toDouble()) : null)
              : Row(children: [
                  const Icon(Icons.cloud_off_outlined, size: 18),
                  const SizedBox(width: 6),
                  Expanded(child: Text('Not saved online${r['serverSyncError'] != null ? ': ${r['serverSyncError']}' : ''}',
                    style: Theme.of(context).textTheme.bodySmall)),
                  TextButton(onPressed: () => _run(() async {
                    if (!await DeliveryServer.sync(reference)) throw StateError('Still not saved online. Check your connection.');
                  }, 'Saved online.'), child: const Text('Retry')),
                ]),
        ),
        const SizedBox(height: 6),
        // After the delivery has ended the chat is closed (the server allows 10 minutes).
        if (delivered || cancelled) const SizedBox.shrink()
        else if (OnlineDeliverySync.isOnline(r))
          // On the full-screen page the Message button is already in the panel.
          Builder(builder: (inner) => TrackingScope.inside(inner) ? const SizedBox.shrink() : OutlinedButton.icon(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => OnlineChatPage(
              deliveryId: '${r['serverId']}', title: 'Messages with your rider'))),
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('Message your rider'),
          ))
        else ChatButton(record: r, role: ChatService.customer),
        if (canCancel) TextButton.icon(
          onPressed: () => _cancel(r),
          icon: const Icon(Icons.cancel_outlined),
          label: Text(TripRules.isTrip(r) ? 'Cancel the whole trip (free before pickup)' : 'Cancel delivery (free before pickup)'),
        ),
      ],
    )));
  }

  /// A short, recognisable place name: the area rather than a road name.
  static String _area(String? label) {
    final parts = (label ?? '').split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return 'Unknown place';
    final road = RegExp(r'\b(street|road|highway|avenue|lane|drive|junction)\b', caseSensitive: false);
    return parts.length > 1 && road.hasMatch(parts.first) ? parts[1] : parts.first;
  }

  static String _when(DateTime? t) {
    if (t == null) return '';
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final l = t.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${days[l.weekday - 1]} ${l.day}/${l.month}, ${two(l.hour)}:${two(l.minute)}';
  }

  static bool _finished(Map<String, dynamic> r) =>
      r['cancelled'] == true || r['status'] == LocalRequestService.stages.last;

  /// Status line, colour and icon for the list.
  ({String text, Color color, IconData icon}) _status(Map<String, dynamic> r) {
    const green = Color(0xFF187344), amber = Color(0xFFB45309), red = Color(0xFFB42318), blue = Color(0xFF1656A0);
    final rider = '${r['assignedRiderName'] ?? 'Your rider'}';
    if (r['cancelled'] == true) return (text: 'Cancelled', color: Colors.grey, icon: Icons.cancel_outlined);
    if (r['outcome'] == 'returned') return (text: 'Returned', color: red, icon: Icons.assignment_return_outlined);
    if (r['status'] == LocalRequestService.stages.last) return (text: 'Delivered', color: green, icon: Icons.check_circle);
    if (r['returnStarted'] != null) return (text: 'Being returned to sender', color: red, icon: Icons.assignment_return_outlined);
    if (r['absentSince'] != null) return (text: '$rider is at the destination', color: amber, icon: Icons.person_search);
    if (r['offerDecision'] == 'accepted') {
      return switch (DispatchService.stageOf(r)) {
        3 => (text: 'Package collected', color: blue, icon: Icons.inventory_2_outlined),
        4 => (text: '$rider is on the way to the receiver', color: blue, icon: Icons.two_wheeler),
        _ => (text: '$rider is on the way to the pickup', color: blue, icon: Icons.two_wheeler),
      };
    }
    final d = DispatchService.dispatchOf(r);
    if (d?['state'] == DispatchService.scheduled) {
      return (text: 'Scheduled · ${_when(DispatchService.scheduledFor(r))}', color: blue, icon: Icons.event);
    }
    if (d?['state'] == DispatchService.noRider) return (text: 'No rider available yet', color: red, icon: Icons.search_off);
    if (d != null) return (text: 'Finding a rider…', color: amber, icon: Icons.search);
    if (OnlineDeliverySync.isOnline(r)) {
      final name = '${r['serverRiderName'] ?? ''}'.trim();
      return switch ('${r['serverSearchState'] ?? ''}') {
        'assigned' => (text: name.isEmpty ? 'Rider assigned' : '$name accepted', color: blue, icon: Icons.two_wheeler),
        'heading_to_pickup' => (text: 'Rider heading to pickup', color: blue, icon: Icons.two_wheeler),
        'collected' => (text: 'Package collected', color: blue, icon: Icons.inventory_2_outlined),
        'on_the_way' => (text: 'On the way', color: blue, icon: Icons.two_wheeler),
        'not_available' => StopView.of('${r['serverPhase']}'),
        'no_rider' => (text: 'No rider available yet', color: red, icon: Icons.search_off),
        'scheduled' => (text: 'Scheduled', color: blue, icon: Icons.event),
        'awaiting_payment' => (text: 'Waiting for your payment', color: amber, icon: Icons.payments_outlined),
        'awaiting_restaurant' => (text: 'Waiting for the restaurant', color: amber, icon: Icons.restaurant),
        'cooking' => (text: 'Being cooked', color: blue, icon: Icons.restaurant),
        _ => (text: 'Finding a rider…', color: amber, icon: Icons.search),
      };
    }
    return (text: 'Saved', color: Colors.grey, icon: Icons.inventory_2_outlined);
  }

  ({String text, Color? color}) _paymentShort(Map<String, dynamic> r) {
    if (!PaymentRules.tracked(r)) return (text: '', color: null);
    if (TripRules.isFollower(r)) return (text: 'In trip price', color: null);
    if (PaymentRules.isPaid(r)) return (text: 'Paid', color: const Color(0xFF187344));
    if (PaymentRules.status(r) == PaymentRules.pendingVerification) return (text: 'Confirming', color: null);
    if (PaymentRules.timing(r) == 'Pay now' && r['cancelled'] != true) return (text: 'Pay now', color: const Color(0xFFB45309));
    return (text: PaymentRules.isCash(r) ? 'Cash' : PaymentRules.timingLabel(r), color: null);
  }

  /// One page for a delivery or a whole trip (opened with drop-off 1, which also has the payment).
  void _open(Map<String, dynamic> r) => Navigator.push(context, MaterialPageRoute(
    builder: (_) => _DeliveryDetailPage(reference: '${_group(r).first['reference']}', body: _card)));

  /// All stops of the trip in riding order (just this one for a normal delivery).
  List<Map<String, dynamic>> _group(Map<String, dynamic> r) =>
      _sameTrip(r)..sort((a, b) => TripRules.stop(a).compareTo(TripRules.stop(b)));

  /// One entry per delivery or trip, in the order of the list.
  List<List<Map<String, dynamic>>> _groups(List<Map<String, dynamic>> all) {
    final seen = <String>{};
    return [for (final r in all) if (!TripRules.isTrip(r) || seen.add('${r['tripId']}')) _group(r)];
  }

  static bool _groupFinished(List<Map<String, dynamic>> g) => g.every(_finished);

  /// "2 of 3 delivered · D495 · Paid"
  static String _tripSummary(List<Map<String, dynamic>> g) {
    final lead = g.first;
    final done = g.where(_delivered).length;
    final total = (lead['tripTotalGmd'] as num?) ?? PaymentRules.amountDue(lead);
    return '$done of ${g.length} delivered · ${gmd(total)} · ${PaymentRules.isPaid(lead) ? 'Paid'
        : lead['cancelled'] == true ? 'Cancelled' : PaymentRules.isCash(lead) ? 'Cash at pickup' : 'Not paid yet'}';
  }

  /// What a stop is doing now, for the card in the list.
  static String _phaseOf(Map<String, dynamic> r, List<Map<String, dynamic>> g) {
    if (r['cancelled'] == true) return 'cancelled';
    if (r['outcome'] == 'returned') return 'returned';
    if (_delivered(r)) return 'delivered';
    final phase = '${r['serverPhase'] ?? ''}';
    return phase.isEmpty || phase == 'null' ? (TripRules.stop(r) == 1 ? 'next' : 'waiting') : phase;
  }

  /// One card for the whole trip, with every stop.
  Widget _tripSummaryCard(List<Map<String, dynamic>> g) {
    final lead = g.first;
    final active = !_groupFinished(g);
    // Before the parcels are collected the whole trip has one status; afterwards every stop has its own.
    final before = active && !g.any((x) => const ['collected', 'on_the_way', 'not_available', 'delivered', 'returned'].contains('${x['serverStatus']}'));
    final status = _status(lead);
    final ask = g.any((x) => x['serverPhase'] == 'handed_back');
    // The other stops are finished: the sender decides about a parcel that was not delivered.
    final choose = g.any((x) => x['serverPhase'] == 'not_available' && !_finished(x)) &&
        !g.any((x) => !_finished(x) && const ['next', 'waiting', 'on_the_way'].contains('${x['serverPhase']}'));
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: () => _open(lead), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(14, 12, 6, 10), child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Trip from ${_area('${lead['pickup']}')} · ${g.length} drop-offs', style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 2),
            Text(_tripSummary(g), style: const TextStyle(fontWeight: FontWeight.w600)),
            if (before) Text(status.text, style: TextStyle(color: status.color, fontWeight: FontWeight.w600)),
            if (choose) const Text('Please choose what to do with the package', style: TextStyle(color: Color(0xFFB45309), fontWeight: FontWeight.bold)),
            if (ask) const Text('Please confirm that you have your package back', style: TextStyle(color: Color(0xFFB45309), fontWeight: FontWeight.bold)),
          ])),
          const Icon(Icons.chevron_right),
        ])),
        Padding(padding: const EdgeInsets.fromLTRB(8, 0, 8, 8), child: StopsList(stops: [
          for (final x in g) {'stop': TripRules.stop(x), 'name': x['recipientName'], 'label': x['destination'],
            'phase': _phaseOf(x, g), 'delivered_at': x['completedAt'], 'returned_at': x['completedAt']},
        ])),
        if (active && lead['serverId'] != null && DeliveryServer.signedIn && PaymentRules.tracked(lead) &&
            !PaymentRules.isCash(lead) && !PaymentRules.isPaid(lead))
          PayNowBar(key: ValueKey('pay-${lead['serverId']}'), deliveryId: '${lead['serverId']}', compact: true),
      ])),
    );
  }

  Widget _summaryOf(List<Map<String, dynamic>> g) => TripRules.isTrip(g.first) ? _tripSummaryCard(g) : _summary(g.first);

  Widget _summary(Map<String, dynamic> r) {
    final status = _status(r);
    final payment = _paymentShort(r);
    final active = !_finished(r);
    final stage = DispatchService.stageOf(r);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(r),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: const EdgeInsets.fromLTRB(14, 12, 6, 12), child: Row(children: [
            CircleAvatar(radius: 20, backgroundColor: status.color.withValues(alpha: 0.18),
              child: Icon(status.icon, color: status.color, size: 22)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('To ${r['recipientName'] ?? 'receiver'}', style: const TextStyle(fontWeight: FontWeight.bold)),
              Text('${_area('${r['pickup']}')} → ${_area('${r['destination']}')}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 4),
              Text(status.text, style: TextStyle(color: status.color, fontWeight: FontWeight.w600)),
            ])),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (PaymentRules.tracked(r) && !TripRules.isFollower(r)) Text(gmd(PaymentRules.amountDue(r)), style: const TextStyle(fontWeight: FontWeight.bold)),
              if (payment.text.isNotEmpty) Text(payment.text,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: payment.color)),
            ]),
            const Icon(Icons.chevron_right),
          ])),
          if (active && r['serverId'] != null && DeliveryServer.signedIn && PaymentRules.tracked(r) &&
              !TripRules.isFollower(r) && !PaymentRules.isCash(r) && !PaymentRules.isPaid(r) && r['cancelled'] != true)
            PayNowBar(key: ValueKey('pay-${r['serverId']}'), deliveryId: '${r['serverId']}', compact: true),
          if (active && r['offerDecision'] == 'accepted')
            LinearProgressIndicator(value: (stage + 1) / LocalRequestService.stages.length, minHeight: 3)
          else if (active && DispatchService.dispatchOf(r)?['state'] == DispatchService.offering)
            const LinearProgressIndicator(minHeight: 3),
        ]),
      ),
    );
  }

  static const _periods = <String>['All', 'Today', 'Past 7 days', 'This month', 'Choose dates…'];
  String period = 'All';
  /// Outcome filter for past deliveries: all, delivered, or not delivered (cancelled / returned).
  static const _outcomes = <String>['All', 'Delivered', 'Cancelled / returned'];
  String outcome = 'All';

  static bool _delivered(Map<String, dynamic> r) =>
      r['cancelled'] != true && r['outcome'] != 'returned' && r['status'] == LocalRequestService.stages.last;

  /// A trip where some parcels were delivered and others not is in both lists.
  bool _inOutcome(List<Map<String, dynamic>> g) => switch (outcome) {
        'Delivered' => g.any(_delivered),
        'Cancelled / returned' => g.any((r) => !_delivered(r)),
        _ => true,
      };
  DateTimeRange? customRange;

  /// When a past delivery finished (delivered, returned or cancelled).
  static DateTime? _groupFinishedAt(List<Map<String, dynamic>> g) {
    DateTime? last;
    for (final r in g) {
      final t = _finishedAt(r);
      if (t != null && (last == null || t.isAfter(last))) last = t;
    }
    return last;
  }

  static DateTime? _finishedAt(Map<String, dynamic> r) =>
      DateTime.tryParse('${r['completedAt'] ?? r['cancelledAt'] ?? r['createdAt'] ?? ''}')?.toLocal();

  bool _inPeriod(List<Map<String, dynamic>> g) {
    if (period == 'All') return true;
    final at = _groupFinishedAt(g);
    if (at == null) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return switch (period) {
      'Today' => !at.isBefore(today),
      'Past 7 days' => !at.isBefore(today.subtract(const Duration(days: 6))),
      'This month' => !at.isBefore(DateTime(now.year, now.month)),
      _ => customRange == null ||
          (!at.isBefore(customRange!.start) && at.isBefore(customRange!.end.add(const Duration(days: 1)))),
    };
  }

  Future<void> _choosePeriod(String value) async {
    if (value != 'Choose dates…') {
      setState(() => period = value);
      return;
    }
    final now = DateTime.now();
    final range = await showDateRangePicker(context: context,
      firstDate: DateTime(now.year - 2), lastDate: now, initialDateRange: customRange,
      helpText: tr('Show deliveries between'));
    if (range != null && mounted) setState(() { customRange = range; period = value; });
  }

  String _periodLabel(String value) {
    if (value != 'Choose dates…' || customRange == null || period != value) return value;
    String d(DateTime t) => '${t.day}/${t.month}/${t.year % 100}';
    return '${d(customRange!.start)} – ${d(customRange!.end)}';
  }

  /// While the deliveries are being fetched, or when that did not work.
  List<Widget> get _fetching => [
    if (OnlineDeliverySync.restoring.value) const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator())
    else if (OnlineDeliverySync.restoreFailed && DeliveryServer.signedIn) const Padding(padding: EdgeInsets.only(bottom: 8),
      child: Text('Some deliveries may be missing. Check your internet, then pull down to try again.',
        style: TextStyle(color: Color(0xFFB45309), fontWeight: FontWeight.w600))),
  ];

  @override
  Widget build(BuildContext context) {
    final all = records ?? const <Map<String, dynamic>>[];
    final groups = _groups(all);
    final active = groups.where((g) => !_groupFinished(g)).toList();
    final finished = groups.where(_groupFinished).toList();
    final pastAll = finished.where(_inPeriod).toList();
    final past = pastAll.where(_inOutcome).toList();
    final deliveredCount = pastAll.where((g) => g.any(_delivered)).length;
    final notDeliveredCount = pastAll.where((g) => g.any((r) => !_delivered(r))).length;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.desk ? 'Bookings for customers' : 'My deliveries'),
          automaticallyImplyLeading: !widget.embedded,
          bottom: TabBar(tabs: [
            Tab(text: 'Active (${active.length})'),
            Tab(text: 'Past (${finished.length})'),
            const Tab(text: 'Coming to me'),
          ]),
        ),
        body: records == null
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(children: [
                RefreshIndicator(onRefresh: OnlineDeliverySync.restore, child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 16), children: [
                    ..._fetching,
                    if (active.isEmpty) const Padding(padding: EdgeInsets.fromLTRB(12, 120, 12, 12),
                      child: Text('No active deliveries. Use "Send a package" on Home to start one.', textAlign: TextAlign.center)),
                    for (final g in active) _summaryOf(g),
                  ])),
                RefreshIndicator(onRefresh: OnlineDeliverySync.restore, child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 16), children: [
                  ..._fetching,
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [
                      for (final p in _periods) Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(_periodLabel(p)),
                          selected: period == p,
                          onSelected: (_) => _choosePeriod(p),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 8),
                  // Delivered or not, with counts for the chosen period.
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [
                      for (final o in _outcomes) ButtonSegment(value: o, label: Text(
                        o == 'All' ? 'All (${pastAll.length})'
                            : o == 'Delivered' ? 'Delivered ($deliveredCount)'
                            : 'Not delivered ($notDeliveredCount)',
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    selected: {outcome},
                    onSelectionChanged: (v) => setState(() => outcome = v.first),
                  ),
                  const SizedBox(height: 8),
                  if (past.isEmpty) Padding(
                    padding: const EdgeInsets.only(top: 32),
                    child: Text(
                      pastAll.isEmpty
                          ? (period == 'All' ? 'No past deliveries yet.' : 'No deliveries in this period.')
                          : outcome == 'Delivered' ? 'No delivered packages in this period.'
                          : 'No cancelled or returned deliveries in this period.',
                      textAlign: TextAlign.center),
                  ),
                  for (final g in past) _summaryOf(g),
                ])),
                // Deliveries other people send to me (opened from a shared link).
                const ComingToMeList(),
              ]),
      ),
    );
  }
}

/// One delivery with all its details and actions; refreshes as it changes.
class _DeliveryDetailPage extends StatefulWidget {
  const _DeliveryDetailPage({required this.reference, required this.body});
  final String reference;
  final Widget Function(Map<String, dynamic> record) body;
  @override
  State<_DeliveryDetailPage> createState() => _DeliveryDetailPageState();
}

class _DeliveryDetailPageState extends State<_DeliveryDetailPage> {
  Map<String, dynamic>? record;
  /// Nothing left to follow (a trip: every stop is finished).
  bool ended = false;

  @override
  void initState() {
    super.initState();
    LocalRequestService.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    LocalRequestService.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final all = await LocalRequestService.recent();
    final match = all.where((x) => x['reference'] == widget.reference).toList();
    final r = match.isEmpty ? null : match.first;
    final group = r == null || !TripRules.isTrip(r) ? [if (r != null) r] : all.where((x) => x['tripId'] == r['tripId']);
    if (mounted) setState(() { record = r; ended = group.every(_MyDeliveriesPageState._finished); });
  }

  static LatLng? _point(Object? lat, Object? lng) =>
      lat is num && lng is num ? LatLng(lat.toDouble(), lng.toDouble()) : null;

  @override
  Widget build(BuildContext context) {
    final r = record;
    // Active online delivery: Bolt-style screen – the map fills the screen and the
    // essentials sit in a panel that slides up; everything else is below them.
    if (r != null && r['serverId'] != null && DeliveryServer.signedIn &&
        !ended) {
      return Scaffold(body: OnlineStatusLine(
        key: ValueKey('full-${r['serverId']}'),
        deliveryId: '${r['serverId']}',
        reference: widget.reference,
        fullScreen: true,
        pickup: _point(r['pickupLat'], r['pickupLng']),
        drop: _point(r['dropLat'], r['dropLng']),
        details: TrackingScope(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PayOnlineCard(deliveryId: '${r['serverId']}'),
          widget.body(r),
        ])),
      ));
    }
    return Scaffold(
      appBar: AppBar(title: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(widget.reference))),
      body: r == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(12), children: [
              // Finished or cancelled online delivery: shows "Paid" or the refund.
              if (r['serverId'] != null && DeliveryServer.signedIn) PayOnlineCard(deliveryId: '${r['serverId']}'),
              widget.body(r),
            ]),
    );
  }
}
