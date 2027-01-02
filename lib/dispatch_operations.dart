import 'dart:async';

import 'package:flutter/material.dart';
import 'brand_title.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'delivery_chat.dart';
import 'main.dart' show DispatchPreviewPage;

import 'dispatch_service.dart';
import 'finance_service.dart';
import 'finance_widgets.dart';
import 'info_button.dart';
import 'online_bookings_page.dart';
import 'deletion_requests_page.dart';
import 'signups_page.dart';
import 'support_chat.dart';
import 'local_request_service.dart';

class DispatchOperationsPage extends StatefulWidget {
  const DispatchOperationsPage({super.key});
  @override
  State<DispatchOperationsPage> createState() => _DispatchOperationsPageState();
}

class _DispatchOperationsPageState extends State<DispatchOperationsPage> {
  List<Map<String, dynamic>> records = const [];
  Map<String, dynamic> ledger = const {};
  Map<String, dynamic> riderState = const {};
  bool loaded = false;
  String period = 'Today';
  /// Summary card chosen on the Live tab. Null until the user taps one;
  /// the most urgent card with items is then selected automatically.
  String? liveFilter;
  Timer? clock;

  @override
  void initState() {
    super.initState();
    LocalRequestService.changes.addListener(_load);
    FinanceLedger.changes.addListener(_load);
    RiderStateStore.changes.addListener(_load);
    _load();
    clock = Timer.periodic(const Duration(seconds: 1), (_) { if (mounted) setState(() {}); });
  }

  @override
  void dispose() {
    clock?.cancel();
    LocalRequestService.changes.removeListener(_load);
    FinanceLedger.changes.removeListener(_load);
    RiderStateStore.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final all = await LocalRequestService.recent();
    final book = await FinanceLedger.load();
    final state = await RiderStateStore.load();
    if (mounted) setState(() { records = all; ledger = book; riderState = state; loaded = true; });
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _run(Future<void> Function() action, String done) async {
    try {
      await action();
      if (mounted) _snack(done);
    } catch (e) {
      if (mounted) _snack(e is StateError ? e.message : e is ArgumentError ? '${e.message}' : '$e');
    }
  }

  /// Asks for an amount and a note. Returns null when cancelled.
  Future<(double, String)?> _amountDialog(String title, String help, double suggested) async {
    final amount = TextEditingController(text: suggested > 0 ? suggested.toStringAsFixed(0) : '');
    final note = TextEditingController();
    final result = await showDialog<(double, String)>(context: context, builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(help),
        const SizedBox(height: 12),
        TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Amount (D)', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(controller: note, decoration: const InputDecoration(labelText: 'Note (optional)', border: OutlineInputBorder())),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(onPressed: () {
          final value = double.tryParse(amount.text.trim());
          if (value == null) return;
          Navigator.pop(dialogContext, (value, note.text));
        }, child: const Text('Save')),
      ],
    ));
    return result;
  }

  Future<String?> _noteDialog(String title, String help) async {
    final note = TextEditingController();
    final result = await showDialog<String>(context: context, builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(help),
        const SizedBox(height: 12),
        TextField(controller: note, minLines: 1, maxLines: 4, decoration: const InputDecoration(labelText: 'Reason *', border: OutlineInputBorder())),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, note.text), child: const Text('Confirm')),
      ],
    ));
    return result;
  }

  /// Removes all simulated deliveries, messages, cash records and rider
  /// settings from this phone. The revenue split is kept.
  Future<void> _clearTestData() async {
    final confirmed = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Clear all test data?'),
      content: const Text('This deletes every delivery request, chat message, cash hand-in, payout, fuel entry and rider setting on this phone. '
          'Your revenue split settings are kept. This cannot be undone.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete test data')),
      ],
    ));
    if (confirmed != true) return;
    await _run(() async {
      final rates = FinanceLedger.rates(await FinanceLedger.load());
      final prefs = await SharedPreferences.getInstance();
      for (final key in [LocalRequestService.storageKey, ChatService.messagesKey, ChatService.readsKey,
          FinanceLedger.storageKey, RiderStateStore.storageKey]) {
        await prefs.remove(key);
      }
      await FinanceLedger.saveRates(rates);
      LocalRequestService.notifyChanged();
      ChatService.changes.value++;
      RiderStateStore.changes.value++;
    }, 'Test data cleared.');
  }

  // ---------------- Live dispatch tab ----------------

  static String _when(DateTime? t) {
    if (t == null) return '';
    final l = t.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.day)}/${two(l.month)} ${two(l.hour)}:${two(l.minute)}';
  }

  /// "Sender → Recipient", the quickest way to recognise a delivery.
  static String _who(Map<String, dynamic> r) =>
      '${r['senderName'] ?? 'Sender'} → ${r['recipientName'] ?? 'Receiver'}';

  void _showOfferHistory(Map<String, dynamic> r) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) {
      final offers = DispatchService.offersOf(r);
      return SafeArea(child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
        Text('Offer history · ${_who(r)}', style: Theme.of(sheet).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
        if (offers.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('No offers yet.')),
        for (final o in offers) ListTile(
          dense: true, contentPadding: EdgeInsets.zero,
          title: Text('${o['riderName']} · ${o['status']}'),
          subtitle: Text('Pickup ETA ${(o['pickupEtaMinutes'] as num?)?.round() ?? '?'} min'
              '${o['reason'] != null ? ' · ${o['reason']}' : ''}'),
        ),
      ]));
    },
  );

  /// One card per group, with a count and an optional explanation.
  Widget _group(String title, int count, List<Widget> rows, {String? info, Color? accent}) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(padding: const EdgeInsets.fromLTRB(16, 8, 8, 8), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold))),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              decoration: BoxDecoration(color: (accent ?? scheme.primary).withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)),
              child: Text('$count', style: TextStyle(fontWeight: FontWeight.bold, color: accent ?? scheme.primary)),
            ),
            if (info != null) InfoButton(info, title: title) else const SizedBox(width: 8),
          ]),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            rows[i],
          ],
        ],
      )),
    );
  }

  Widget _row({required String title, required String subtitle, String? status, Color? statusColor,
      Widget? action, VoidCallback? onTap}) => ListTile(
    contentPadding: const EdgeInsets.only(right: 4),
    onTap: onTap,
    title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
    subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(subtitle),
      if (status != null) Text(status, style: TextStyle(fontWeight: FontWeight.bold, color: statusColor)),
    ]),
    trailing: action,
  );

  /// One summary card; exactly one is selected at a time, like a tab.
  Widget _summaryTile(String key, String label, int value, Color color, String active) {
    final selected = active == key;
    final scheme = Theme.of(context).colorScheme;
    return Expanded(child: Card(
      margin: const EdgeInsets.symmetric(horizontal: 3),
      color: selected ? Color.alphaBlend(color.withValues(alpha: 0.22), scheme.surface) : null,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? color : Colors.transparent, width: 2.5)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => liveFilter = key),
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6), child: Column(children: [
          Text('$value', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: color)),
          Text(label, textAlign: TextAlign.center, maxLines: 2,
            style: TextStyle(fontSize: 12, fontWeight: selected ? FontWeight.bold : FontWeight.normal)),
        ])),
      ),
    ));
  }

  Widget _liveTab() {
    final waiting = records.where((r) {
      final d = DispatchService.dispatchOf(r);
      return d != null && r['offerDecision'] != 'accepted' && r['status'] != LocalRequestService.stages.last &&
          (d['state'] == DispatchService.offering || d['state'] == DispatchService.noRider);
    }).toList();
    final scheduledList = records.where((r) => r['cancelled'] != true &&
        DispatchService.dispatchOf(r)?['state'] == DispatchService.scheduled).toList()
      ..sort((a, b) => (DispatchService.scheduledFor(a) ?? DateTime(2100)).compareTo(DispatchService.scheduledFor(b) ?? DateTime(2100)));
    final undispatched = records.where((r) => DispatchService.dispatchOf(r) == null && r['offerDecision'] == null && r['cancelled'] != true &&
        (r['status'] ?? LocalRequestService.stages.first) == LocalRequestService.stages.first).toList();
    final withCoordinates = undispatched.where((r) => DispatchService.pickupPoint(r) != null && DispatchService.dropPoint(r) != null).toList();
    final electronic = records.where((r) => PaymentRules.tracked(r) && !PaymentRules.isCash(r) && !PaymentRules.isPaid(r) &&
        r['cancelled'] != true).toList()
      // Customers who say they have paid come first: those need action now.
      ..sort((a, b) => (PaymentRules.status(b) == PaymentRules.pendingVerification ? 1 : 0)
          .compareTo(PaymentRules.status(a) == PaymentRules.pendingVerification ? 1 : 0));
    final cashUnpaid = records.where((r) => PaymentRules.tracked(r) && PaymentRules.isCash(r) && !PaymentRules.isPaid(r) &&
        r['offerDecision'] == 'accepted' && r['cancelled'] != true).toList();
    final refunds = records.where((r) => r['refundDueGmd'] is num && r['refundedAt'] == null).toList();
    final paymentProblems = records.where((r) => r['paymentProblem'] is Map && r['paymentProblemResolvedAt'] == null).toList();
    final returnCharges = records.where((r) => r['returnFeeGmd'] is num && r['returnFeePaidAt'] == null).toList();
    final cancelledToday = records.where((r) => r['cancelled'] == true &&
        FinancePeriod.contains('Today', DateTime.tryParse('${r['cancelledAt'] ?? ''}'))).length;
    final assignedToday = records.where((r) => r['offerDecision'] == 'accepted' &&
        FinancePeriod.contains('Today', DateTime.tryParse('${r['acceptedAt'] ?? ''}'))).length;
    final followUps = refunds.length + paymentProblems.length + returnCharges.length + cashUnpaid.length;
    final payments = electronic.length;
    final assigned = records.where((r) => r['offerDecision'] == 'accepted' &&
        FinancePeriod.contains('Today', DateTime.tryParse('${r['acceptedAt'] ?? ''}'))).toList();
    // Until the user chooses, open the most urgent card that has something in it.
    final active = liveFilter ??
        (waiting.isNotEmpty || undispatched.isNotEmpty || scheduledList.isNotEmpty ? 'waiting'
          : payments > 0 ? 'payments'
          : followUps > 0 ? 'followups'
          : 'assigned');
    bool show(String key) => active == key;
    final selectedEmpty = switch (active) {
      'waiting' => waiting.isEmpty && undispatched.isEmpty && scheduledList.isEmpty,
      'payments' => payments == 0,
      'followups' => followUps == 0,
      _ => assigned.isEmpty,
    };
    final allClear = waiting.isEmpty && undispatched.isEmpty && payments == 0 && followUps == 0;
    const amber = Color(0xFFB45309), red = Color(0xFFB42318), green = Color(0xFF187344);

    return ListView(padding: const EdgeInsets.all(12), children: [
      Row(children: [
        _summaryTile('waiting', 'Waiting for rider', waiting.length, waiting.isEmpty ? green : amber, active),
        _summaryTile('payments', 'Payments to confirm', payments, payments == 0 ? green : amber, active),
        _summaryTile('followups', 'Follow-ups', followUps, followUps == 0 ? green : red, active),
        _summaryTile('assigned', 'Assigned today', assignedToday, Theme.of(context).colorScheme.primary, active),
      ]),
      const SizedBox(height: 4),
      if (selectedEmpty) Card(child: ListTile(
        leading: const Icon(Icons.check_circle_outline, color: green),
        title: Text(allClear ? 'All clear' : 'Nothing here right now'),
        subtitle: Text(allClear ? 'Nothing needs your attention right now.' : 'Tap another card above to see its list.'),
      )),
      if (cancelledToday > 0) Padding(padding: const EdgeInsets.only(top: 6, left: 4),
        child: Text('$cancelledToday cancelled today', style: Theme.of(context).textTheme.bodySmall)),
      const SizedBox(height: 12),

      if (show('assigned') && assigned.isNotEmpty) _group('Assigned today', assigned.length, [
        for (final r in assigned) _row(
          title: _who(r),
          subtitle: '${r['reference']} · ${r['assignedRiderName'] ?? 'Rider'}',
          status: r['cancelled'] == true ? 'Cancelled' : '${r['status'] ?? ''}',
        ),
      ]),
      if (show('waiting') && waiting.isNotEmpty) _group('Waiting for a rider', waiting.length, accent: amber,
        info: 'Each rider gets 2 minutes. Rejection or no answer moves the offer to the next nearest rider. Tap a row for its offer history.',
        [for (final r in waiting) () {
          final d = DispatchService.dispatchOf(r)!;
          final offer = DispatchService.currentOffer(r);
          final noRider = d['state'] == DispatchService.noRider;
          return _row(
            title: _who(r),
            subtitle: '${'${r['reference']}'} · ${gmd(PaymentRules.fee(r))}',
            status: offer != null ? 'Offered to ${offer['riderName']} · ${DispatchService.secondsLeft(offer)} s left'
                : noRider ? 'No rider available yet' : '${d['message'] ?? ''}',
            statusColor: noRider ? red : amber,
            onTap: () => _showOfferHistory(r),
            action: noRider ? TextButton(
              onPressed: () => _run(() => DispatchService.startDispatch('${r['reference']}'),
                'New search started. Riders who declined earlier may be offered it again.'),
              child: const Text('Search again')) : null,
          );
        }()]),

      if (show('waiting') && scheduledList.isNotEmpty) _group('Scheduled', scheduledList.length,
        info: 'Scheduled deliveries are offered to riders automatically 45 minutes before the pickup time.', [
        for (final r in scheduledList) _row(
          title: _who(r),
          subtitle: '${r['reference']} · ${gmd(PaymentRules.fee(r))}',
          status: 'Pickup ${_when(DispatchService.scheduledFor(r))}',
        ),
      ]),
      if (show('waiting') && undispatched.isNotEmpty) _group('Saved but not dispatched', undispatched.length, [
        for (final r in withCoordinates) _row(
          title: _who(r), subtitle: '${r['reference']}',
          action: TextButton(
            onPressed: () => _run(() => DispatchService.startDispatch('${r['reference']}'), 'Automatic dispatch started.'),
            child: const Text('Dispatch')),
        ),
        if (undispatched.length > withCoordinates.length) Padding(padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text('${undispatched.length - withCoordinates.length} older test request(s) have no map location and cannot be dispatched.')),
      ]),

      if (show('payments') && payments > 0) _group('Payments to confirm', payments, accent: amber,
        info: 'Simulates the payment provider (Wave, APS, card) confirming a payment. Riders cannot do this. '
            'Customers who say they have paid are listed first.', [
        for (final r in electronic) _row(
          title: _who(r),
          subtitle: '${gmd(PaymentRules.amountDue(r))} · ${PaymentRules.method(r)} · ${PaymentRules.timingLabel(r)} · ${'${r['reference']}'}',
          status: PaymentRules.status(r) == PaymentRules.pendingVerification ? 'Customer has paid – confirm' : 'Not paid yet',
          statusColor: PaymentRules.status(r) == PaymentRules.pendingVerification ? green : null,
          action: TextButton(
            onPressed: () => _run(() => PaymentActions.confirmElectronicByProvider('${r['reference']}'), 'Payment confirmed.'),
            child: const Text('Confirm')),
        ),
      ]),

      if (show('followups') && followUps > 0) _group('Follow-ups', followUps, accent: red,
        info: 'Refunds for paid cancellations, payment problems reported by customers, return charges '
            '(half the delivery charge) and cash the rider could not confirm.', [
        for (final r in paymentProblems) _row(
          title: _who(r),
          subtitle: '${(r['paymentProblem'] as Map)['details']}',
          status: 'Payment problem · ${PaymentRules.statusLabel(r)} · rider ${r['assignedRiderName'] ?? '—'}',
          statusColor: red,
          action: TextButton(
            onPressed: () => _run(() => LocalRequestService.setFields('${r['reference']}',
              {'paymentProblemResolvedAt': DateTime.now().toIso8601String()}, history: 'Payment problem resolved by Dispatch'), 'Marked as resolved.'),
            child: const Text('Resolved')),
        ),
        for (final r in refunds) _row(
          title: _who(r),
          subtitle: '${PaymentRules.method(r)} · cancelled by customer',
          status: 'Refund ${gmd(r['refundDueGmd'] as num)} due',
          action: TextButton(
            onPressed: () => _run(() => LocalRequestService.setFields('${r['reference']}',
              {'refundedAt': DateTime.now().toIso8601String()}, history: 'Refund recorded by Dispatch'), 'Refund recorded.'),
            child: const Text('Refunded')),
        ),
        for (final r in returnCharges) _row(
          title: _who(r),
          subtitle: r['outcome'] == 'returned' ? 'Returned to sender' : 'Return in progress',
          status: 'Return charge ${gmd(r['returnFeeGmd'] as num)}',
          action: TextButton(
            onPressed: () => _run(() => LocalRequestService.setFields('${r['reference']}',
              {'returnFeePaidAt': DateTime.now().toIso8601String()}, history: 'Return charge recorded as paid'), 'Return charge recorded.'),
            child: const Text('Paid')),
        ),
        for (final r in cashUnpaid) _row(
          title: _who(r),
          subtitle: '${gmd(PaymentRules.amountDue(r))} cash · ${r['assignedRiderName'] ?? 'Rider'} · ${PaymentRules.timingLabel(r)}',
          status: 'Cash not yet confirmed by the rider',
          action: TextButton(
            onPressed: () async {
              final reason = await _noteDialog('Confirm cash for the rider',
                'Use only if the rider cannot confirm it (e.g. phone problem). Confirm only after checking with the customer that they paid.');
              if (reason == null) return;
              await _run(() => PaymentActions.confirmCashByDispatch('${r['reference']}', reason), 'Cash receipt recorded as an exception.');
            },
            child: const Text('Confirm')),
        ),
      ]),
    ]);
  }

  // ---------------- Riders & cash tab ----------------

  Widget _ridersTab() {
    return ListView(padding: const EdgeInsets.all(16), children: [
      InfoHeading('Riders', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        info: 'Riders hand in all the cash they collect. Their commission is paid to them separately.'),
      for (final rider in SpectrumRiders.all) Builder(builder: (context) {
        final today = EarningsCalculator.rider(rider.id, records, ledger, 'Today');
        final active = DispatchService.activeFor(rider.id, records).length;
        final online = RiderStateStore.isOnline(riderState, rider.id);
        final rating = DispatchService.ratingOf(rider.id, records);
        Widget line(String label, String value, {bool bold = false}) => Row(children: [
          Expanded(child: Text(label)),
          Text(value, style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.w500)),
        ]);
        return Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(Icons.circle, size: 12, color: online ? const Color(0xFF187344) : Colors.grey),
              const SizedBox(width: 8),
              Expanded(child: Text('${rider.name} · ${rider.motorcycle} · ${rider.baseName}',
                style: const TextStyle(fontWeight: FontWeight.bold))),
            ]),
            const SizedBox(height: 6),
            line('Active deliveries', '$active of 3'),
            line('Customer rating', rating.count == 0 ? 'No ratings yet' : '${rating.average.toStringAsFixed(1)} ★ (${rating.count})'),
            line('Today: deliveries / earnings', '${today.deliveries} / ${gmd(today.earnings)}'),
            line('Cash collected (all time)', gmd(today.cashCollectedAllTime)),
            line('Cash still to hand in', gmd(today.cashToRemit), bold: true),
            line('Earnings waiting to be paid', gmd(today.payoutPending), bold: true),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () async {
                final input = await _amountDialog('Cash handed in by ${rider.name}',
                  'Record cash the rider has handed to SmileYobu.', today.cashToRemit);
                if (input == null) return;
                await _run(() => FinanceLedger.recordRemittance(rider.id, input.$1, input.$2), 'Cash hand-in recorded.');
              },
              child: const Text('Record cash handed in'),
            ),
            const SizedBox(height: 6),
            OutlinedButton(
              onPressed: () async {
                final input = await _amountDialog('Pay ${rider.name}',
                  'Record earnings (commission) paid to the rider.', today.payoutPending);
                if (input == null) return;
                await _run(() => FinanceLedger.recordPayout(rider.id, input.$1, input.$2), 'Payout recorded.');
              },
              child: const Text('Record payout to rider'),
            ),
          ],
        )));
      }),
    ]);
  }

  // ---------------- Business tab ----------------

  Future<void> _editRates() async {
    final rates = FinanceLedger.rates(ledger);
    final commission = TextEditingController(text: (rates.riderCommission * 100).toStringAsFixed(0));
    final fuel = TextEditingController(text: (rates.fuelProvision * 100).toStringAsFixed(0));
    final maintenance = TextEditingController(text: (rates.maintenanceProvision * 100).toStringAsFixed(0));
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Trial revenue split'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Applies to deliveries accepted from now on. Earlier deliveries keep the rate they were accepted with.'),
        const SizedBox(height: 12),
        TextField(controller: commission, keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Rider commission (%)', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(controller: fuel, keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Fuel provision (%)', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(controller: maintenance, keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Maintenance provision (%)', border: OutlineInputBorder())),
        const SizedBox(height: 8),
        const Text('The business keeps whatever remains.'),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Save')),
      ],
    ));
    final c = double.tryParse(commission.text.trim());
    final f = double.tryParse(fuel.text.trim());
    final m = double.tryParse(maintenance.text.trim());
    if (saved != true) return;
    if (c == null || f == null || m == null || !FinanceRates.valid(c / 100, f / 100, m / 100)) {
      if (mounted) _snack('Enter percentages that add up to 100% or less.');
      return;
    }
    await _run(() => FinanceLedger.saveRates(
      FinanceRates(riderCommission: c / 100, fuelProvision: f / 100, maintenanceProvision: m / 100)), 'Rates saved.');
  }

  Future<void> _recordFuel() async {
    final litres = TextEditingController();
    final cost = TextEditingController();
    final odometer = TextEditingController();
    var motorcycle = SpectrumRiders.all.first.motorcycle;
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, update) => AlertDialog(
        title: const Text('Record fuel purchase'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(
            initialValue: motorcycle,
            decoration: const InputDecoration(labelText: 'Motorcycle', border: OutlineInputBorder()),
            items: SpectrumRiders.all.map((r) => DropdownMenuItem(value: r.motorcycle,
              child: Text('${r.motorcycle} (${r.name})'))).toList(),
            onChanged: (v) => update(() => motorcycle = v ?? motorcycle),
          ),
          const SizedBox(height: 12),
          TextField(controller: litres, keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Litres', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          TextField(controller: cost, keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Cost (D)', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          TextField(controller: odometer, keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Odometer reading (km, optional)', border: OutlineInputBorder())),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Save')),
        ],
      ),
    ));
    final l = double.tryParse(litres.text.trim());
    final c = double.tryParse(cost.text.trim());
    final o = odometer.text.trim().isEmpty ? null : double.tryParse(odometer.text.trim());
    if (saved != true) return;
    if (l == null || c == null) {
      if (mounted) _snack('Enter the litres and the cost.');
      return;
    }
    await _run(() => FinanceLedger.recordFuel(motorcycle: motorcycle, litres: l, cost: c, odometerKm: o), 'Fuel purchase recorded.');
  }

  Widget _businessTab() {
    final rates = FinanceLedger.rates(ledger);
    final s = EarningsCalculator.business(records, ledger, period, SpectrumRiders.all.map((r) => r.id));
    final fuel = FinanceLedger.entries(ledger, 'fuel').reversed.toList();
    Widget line(String label, String value, {bool bold = false, Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(child: Text(label)),
        Text(value, style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.w500, color: color)),
      ]),
    );
    final fuelGap = s.fuelProvision - s.fuelSpend;
    return ListView(padding: const EdgeInsets.all(16), children: [
      DropdownButtonFormField<String>(
        initialValue: period,
        decoration: const InputDecoration(labelText: 'Period', border: OutlineInputBorder()),
        items: FinancePeriod.options.map((p) => DropdownMenuItem(value: p, child: Text(p))).toList(),
        onChanged: (v) { if (v != null) setState(() => period = v); },
      ),
      const SizedBox(height: 12),
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(children: [
        line('Completed deliveries', '${s.deliveries}'),
        line('Distance delivered (estimated)', '${s.km.toStringAsFixed(1)} km'),
        line('Delivery revenue', gmd(s.revenue), bold: true),
        line('Rider commission', '− ${gmd(s.riderCommission)}'),
        line('Fuel provision (${(rates.fuelProvision * 100).round()}%)', '− ${gmd(s.fuelProvision)}'),
        line('Maintenance provision (${(rates.maintenanceProvision * 100).round()}%)', '− ${gmd(s.maintenanceProvision)}'),
        const Divider(),
        line('Business share', gmd(s.businessShare), bold: true),
        const SizedBox(height: 6),
        line('Cash held by riders (all time)', gmd(s.cashOutstanding)),
      ]))),
      const Align(alignment: Alignment.centerRight, child: InfoButton(
        'The business share must still cover dispatch, maintenance, insurance, payment fees and other costs. It is not profit.',
        title: 'Business share')),
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Trial split: rider ${(rates.riderCommission * 100).round()}% · fuel ${(rates.fuelProvision * 100).round()}% · '
              'maintenance ${(rates.maintenanceProvision * 100).round()}% · business ${(rates.businessShare * 100).round()}%',
            style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: _editRates, child: const Text('Change rates')),
        ],
      ))),
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Fuel (SmileYobu-owned motorcycles)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          line('Actual fuel bought', '${gmd(s.fuelSpend)} · ${s.fuelLitres.toStringAsFixed(1)} L'),
          line('Fuel provision from deliveries', gmd(s.fuelProvision)),
          line(fuelGap >= 0 ? 'Provision left over' : 'Fuel above provision', gmd(fuelGap.abs()),
            bold: true, color: fuelGap >= 0 ? const Color(0xFF187344) : const Color(0xFFB42318)),
          line('Fuel cost per delivered km', s.km > 0 ? gmd(s.fuelCostPerKm) : 'n/a'),
          const SizedBox(height: 8),
          FilledButton.icon(onPressed: _recordFuel, icon: const Icon(Icons.local_gas_station_outlined),
            label: const Text('Record fuel purchase')),
          if (fuel.isNotEmpty) ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('Fuel log (${fuel.length})'),
            children: [
              for (final f in fuel) ListTile(
                dense: true, contentPadding: EdgeInsets.zero,
                title: Text('${f['motorcycle']} · ${(f['litres'] as num?)?.toStringAsFixed(1) ?? '?'} L · ${gmd((f['cost'] as num?) ?? 0)}'),
                subtitle: Text('${'${f['at'] ?? ''}'.split('T').first}'
                    '${f['odometerKm'] != null ? ' · odometer ${(f['odometerKm'] as num).toStringAsFixed(0)} km' : ''}'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Align(alignment: Alignment.centerRight, child: InfoButton(
            'Cost per km uses estimated delivery distance only. Recording odometer readings at each fill-up will allow true consumption per motorcycle.',
            title: 'Fuel cost per km')),
        ],
      ))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const BrandTitle(suffix: 'Dispatch'),
          actions: [
            IconButton(tooltip: 'Website sign-ups', icon: const Icon(Icons.how_to_reg_outlined),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SignupsPage()))),
            IconButton(tooltip: 'Online bookings', icon: const Icon(Icons.cloud_outlined),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const OnlineBookingsPage()))),
            const SupportChatButton(role: SupportChat.spectrum),
            DispatchMoreButton(onClearTestData: _clearTestData),
          ],
          bottom: const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
            Tab(text: 'Overview'),
            Tab(text: 'Live'),
            Tab(text: 'Riders & cash'),
            Tab(text: 'Business'),
          ]),
        ),
        body: !loaded
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(children: [const DispatchPreviewPage(embedded: true), _liveTab(), _ridersTab(), _businessTab()]),
      ),
    );
  }
}
