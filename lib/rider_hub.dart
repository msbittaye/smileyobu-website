import 'dart:async';

import 'package:flutter/material.dart';

import 'delivery_chat.dart';
import 'dispatch_policy.dart';
import 'dispatch_service.dart';
import 'finance_service.dart';
import 'finance_widgets.dart';
import 'local_request_service.dart';
import 'main.dart' show RiderDemo, RiderDashboardPage;
import 'offer_alert.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'delivery_handover.dart';
import 'info_button.dart';
import 'location_services.dart';
import 'spectrum_map_layer.dart';
import 'sy_map.dart';
import 'route_planner.dart';

const _rejectionReasons = <String>[
  'Too far from pickup',
  'Motorcycle problem',
  'Package too large for motorcycle',
  'Not available for this delivery',
  'Other',
];

class RiderHubPage extends StatefulWidget {
  const RiderHubPage({super.key, this.initialRiderId});
  final String? initialRiderId;
  @override
  State<RiderHubPage> createState() => _RiderHubPageState();
}

class _RiderHubPageState extends State<RiderHubPage> {
  String? riderId;
  Map<String, dynamic> riderState = const {};
  List<Map<String, dynamic>> records = const [];
  Map<String, dynamic> ledger = const {};
  Timer? clock;
  int seconds = 0;
  bool busy = false;
  bool loaded = false;

  @override
  void initState() {
    super.initState();
    LocalRequestService.changes.addListener(_load);
    RiderStateStore.changes.addListener(_load);
    FinanceLedger.changes.addListener(_load);
    _load();
    clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => seconds++);
      // Repeat the alert every 20 seconds while an offer waits on this screen.
      if (seconds % 20 == 0 && offers.isNotEmpty) OfferAlert.play();
    });
  }

  @override
  void dispose() {
    clock?.cancel();
    LocalRequestService.changes.removeListener(_load);
    RiderStateStore.changes.removeListener(_load);
    FinanceLedger.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final all = await LocalRequestService.recent();
    final state = await RiderStateStore.load();
    final book = await FinanceLedger.load();
    if (!mounted) return;
    setState(() {
      records = all;
      riderState = state;
      ledger = book;
      riderId ??= SpectrumRiders.byId(widget.initialRiderId)?.id ?? RiderStateStore.deviceRider(state);
      loaded = true;
    });
  }

  SimulatedRider get rider => SpectrumRiders.byId(riderId) ?? SpectrumRiders.all.first;

  List<Map<String, dynamic>> get offers => records.where((r) {
    final offer = DispatchService.currentOffer(r);
    return offer != null && offer['riderId'] == rider.id && DispatchService.secondsLeft(offer) > 0;
  }).toList();

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _accept(Map<String, dynamic> r) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final error = await DispatchService.accept('${r['reference']}', rider.id);
      if (!mounted) return;
      _snack(error ?? 'Delivery accepted. It has been added to your route.');
    } catch (e) {
      if (mounted) _snack('$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _reject(Map<String, dynamic> r) async {
    final acceptance = DispatchService.acceptanceOf(rider.id, records);
    final reason = await showDialog<String>(context: context, builder: (_) => _RejectDialog(
      before: acceptance.total == 0 ? null : acceptance.accepted / acceptance.total,
      after: acceptance.accepted / (acceptance.total + 1)));
    if (reason == null || !mounted) return;
    setState(() => busy = true);
    try {
      await DispatchService.reject('${r['reference']}', rider.id, reason);
      if (mounted) _snack('Offer rejected. It has been passed to the next rider.');
    } catch (e) {
      if (mounted) _snack(e is StateError ? e.message : '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String _countdown(int secs) => '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';

  Widget _offerCard(Map<String, dynamic> r) {
    final offer = DispatchService.currentOffer(r)!;
    final secs = DispatchService.secondsLeft(offer);
    final combined = (offer['activeOrdersAtOffer'] as num?)?.toInt() ?? 0;
    final rates = FinanceLedger.rates(ledger);
    final earnings = PaymentRules.fee(r) * EarningsCalculator.commissionRate(r, rates);
    final cash = PaymentRules.isCash(r);
    final pickup = DispatchService.pickupPoint(r), drop = DispatchService.dropPoint(r);
    final toPickup = (offer['pickupEtaMinutes'] as num?)?.toDouble() ?? 0;
    final tripMinutes = pickup != null && drop != null ? RoutePlanner.travelMinutes(pickup, drop) : 0.0;
    final totalMinutes = (toPickup + tripMinutes + 2 * RouteRules.stopMinutes).round();
    final km = (r['estimatedKm'] as num?)?.toDouble();
    final scheme = Theme.of(context).colorScheme;
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFF59E0B), width: 2)),
      child: Padding(padding: const EdgeInsets.fromLTRB(16, 10, 8, 16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Chip(avatar: Icon(Icons.two_wheeler, size: 18), label: Text('Delivery'), visualDensity: VisualDensity.compact),
            if (combined > 0) ...[
              const SizedBox(width: 6),
              const Chip(label: Text('On your route'), visualDensity: VisualDensity.compact),
            ],
          ]),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(gmd(earnings), style: const TextStyle(fontSize: 40, fontWeight: FontWeight.bold)),
              Text('Your earnings',
                style: TextStyle(color: scheme.onSurfaceVariant)),
              const SizedBox(height: 10),
              Row(children: [
                const Icon(Icons.schedule, size: 18),
                const SizedBox(width: 6),
                Text('$totalMinutes min${km == null ? '' : ' (${km.toStringAsFixed(1)} km)'} total',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              ]),
              if (pickup != null && drop != null) Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: OfferRouteMap(pickup: pickup, drop: drop),
              ),
              _routeLine(Icons.radio_button_checked, '${r['pickup'] ?? ''}', 'Pickup in about ${toPickup.round()} min'),
              _routeLine(Icons.place, '${r['destination'] ?? ''}', null),
              const SizedBox(height: 6),
              Text(cash ? 'Collect ${gmd(PaymentRules.amountDue(r))} in cash' : '${PaymentRules.method(r)} · nothing to collect',
                style: const TextStyle(fontWeight: FontWeight.w600)),
              if (combined > 0) Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Adds at most ${(offer['addedDelayMinutes'] as num?)?.round() ?? 0} min to your $combined current deliver${combined == 1 ? 'y' : 'ies'}.',
                  style: const TextStyle(color: Color(0xFF1656A0))),
              ),
              const SizedBox(height: 14),
              SizedBox(height: 56, child: Row(children: [
                Expanded(child: OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFB42318),
                    side: const BorderSide(color: Color(0xFFB42318), width: 1.5), minimumSize: const Size(0, 56)),
                  onPressed: busy ? null : () => _reject(r),
                  child: const Text('Decline', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                )),
                const SizedBox(width: 10),
                Expanded(flex: 2, child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white,
                  minimumSize: const Size(0, 56)),
                onPressed: busy ? null : () => _accept(r),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  const Text('Accept', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(width: 12),
                  SizedBox(width: 30, height: 30, child: Stack(alignment: Alignment.center, children: [
                    CircularProgressIndicator(value: secs / SpectrumDispatchPolicy.offerSeconds, strokeWidth: 3,
                      color: Colors.white, backgroundColor: Colors.white24),
                    Text('${(secs + 59) ~/ 60}m', style: const TextStyle(fontSize: 10, color: Colors.white)),
                  ])),
                ]),
              )),
              ])),
              const SizedBox(height: 4),
              Text('${_countdown(secs)} left. No answer passes the offer to the next rider.',
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
            ]),
          ),
        ],
      )),
    );
  }

  Widget _routeLine(IconData icon, String place, String? note) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 18),
      const SizedBox(width: 8),
      Expanded(child: Text(note == null ? place : '$place\n$note')),
    ]),
  );

  static String _short(String? place) {
    final first = (place ?? '').split(',').first.trim();
    return first.isEmpty ? 'Unnamed place' : first;
  }

  /// One card for the whole route: map of all stops, total time, the stops.
  Widget _routeCard(List<Map<String, dynamic>> active) {
    final stops = DispatchService.remainingStops(active, RiderStateStore.routeOrder(riderState, rider.id));
    final start = DispatchService.positionOf(rider, records);
    final times = RoutePlanner.arrivals(start, stops);
    final total = times.isEmpty ? 0 : (times.last + RouteRules.stopMinutes).round();
    String who(RouteStop stop) {
      final r = active.where((x) => x['reference'] == stop.reference).toList();
      if (r.isEmpty) return '';
      return stop.isPickup ? '${r.first['senderName'] ?? ''}' : '${r.first['recipientName'] ?? ''}';
    }
    return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text('Your route', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold))),
          if (stops.isNotEmpty) Text('About $total min · ${stops.length} stop${stops.length == 1 ? '' : 's'}',
            style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
        if (stops.isNotEmpty) ...[
          const SizedBox(height: 10),
          StopsRouteMap(start: start, stops: stops),
          const SizedBox(height: 6),
        ],
        if (stops.isEmpty) const Text('No stops left.'),
        for (var i = 0; i < stops.length; i++) _stopTile(i, stops[i], who(stops[i]),
          i < times.length ? times[i].round() : null),
      ],
    )));
  }

  Widget _stopTile(int index, RouteStop stop, String person, int? minutes) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(children: [
      CircleAvatar(radius: 13, backgroundColor: stop.isPickup ? const Color(0xFFFFE4D0) : const Color(0xFFD9F3E3),
        child: Text('${index + 1}', style: const TextStyle(fontSize: 12, color: Colors.black))),
      const SizedBox(width: 10),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${stop.isPickup ? 'Pick up' : 'Deliver'} · ${_short(stop.label)}', style: const TextStyle(fontWeight: FontWeight.w600)),
        if (person.trim().isNotEmpty) Text(person, style: Theme.of(context).textTheme.bodySmall),
      ])),
      if (minutes != null) Text('~$minutes min', style: Theme.of(context).textTheme.bodySmall),
    ]),
  );

  /// Compact card per delivery: who, stage, payment, and actions.
  Widget _activeCard(Map<String, dynamic> r) {
    final stage = DispatchService.stageOf(r);
    final issue = r['stageIssue'] is Map;
    final collected = stage >= 3;
    final collect = PaymentRules.amountToCollect(r);
    final scheme = Theme.of(context).colorScheme;
    Widget chip(String text, {Color? color}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: (color ?? scheme.primary).withValues(alpha: 0.15), borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color ?? scheme.primary)),
    );
    return Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(collected
            ? 'To ${r['recipientName'] ?? 'receiver'} · ${_short('${r['destination']}')}'
            : 'From ${r['senderName'] ?? 'sender'} · ${_short('${r['pickup']}')}',
          style: const TextStyle(fontWeight: FontWeight.bold)),
        Text('${r['reference']}', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          chip(issue ? 'Paused – issue' : '${stage + 1}/6 · ${_stageShort(stage)}',
            color: issue ? const Color(0xFFB42318) : null),
          chip(collect > 0 ? 'Collect ${gmd(collect)}' : PaymentRules.statusLabel(r),
            color: PaymentRules.isPaid(r) ? const Color(0xFF187344) : const Color(0xFFB45309)),
          if (DeliveryOutcomes.expectedBy(r) != null)
            chip('By ${DeliveryOutcomes.clock(DeliveryOutcomes.expectedBy(r)!)}', color: scheme.onSurfaceVariant),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: FilledButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => RiderDemo(savedPreview: r))),
            child: const Text('Open'),
          )),
          const SizedBox(width: 8),
          ChatButton(record: r, role: ChatService.rider),
        ]),
      ],
    )));
  }

  static String _stageShort(int stage) => switch (stage) {
    1 => 'Accepted',
    2 => 'To pickup',
    3 => 'Collected',
    4 => 'To receiver',
    5 => 'Delivered',
    _ => 'New',
  };

  Future<void> _openSettings() {
    var alertAll = RiderStateStore.alertAllRiders(riderState);
    return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: StatefulBuilder(
        builder: (sheet, update) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Rider settings (testing)', style: Theme.of(sheet).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: rider.id,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'This phone is acting as', border: OutlineInputBorder()),
            items: SpectrumRiders.all.map((x) => DropdownMenuItem(value: x.id,
              child: Text('${x.name} · ${x.baseName}', overflow: TextOverflow.ellipsis))).toList(),
            onChanged: (v) {
              if (v == null) return;
              setState(() => riderId = v);
              RiderStateStore.setDeviceRider(v);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Sound alert for offers to any rider'),
            value: alertAll,
            onChanged: (v) {
              update(() => alertAll = v);
              RiderStateStore.setAlertAllRiders(v);
            },
          ),
          Text('Motorcycle ${rider.motorcycle}. Starts in ${rider.baseName}; after each pickup or drop-off '
              'the rider is treated as being at that stop.', style: Theme.of(sheet).textTheme.bodySmall),
        ]),
      ),
    )),
    );
  }

  Widget _deliveriesTab(bool online, List<Map<String, dynamic>> active, List<Map<String, dynamic>> pending) =>
    ListView(padding: const EdgeInsets.all(16), children: [
      Card(child: SwitchListTile(
        title: Text(online ? 'Online' : 'Offline', style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(online ? 'Receiving offers' : 'Not receiving offers'),
        value: online,
        onChanged: (v) => RiderStateStore.setOnline(rider.id, v),
      )),
      const SizedBox(height: 4),
      if (pending.isEmpty)
        Card(child: ListTile(
          leading: const Icon(Icons.notifications_none),
          title: Text(online ? 'No offers right now' : 'Go online to receive offers'),
          trailing: const InfoButton('New offers appear here with a sound alert. You have 2 minutes to accept; '
              'if you do not answer, the offer passes to the next nearest rider.', title: 'Offers'),
        ))
      else
        for (final r in pending) _offerCard(r),
      const SizedBox(height: 12),
      InfoHeading('Active deliveries (${active.length} of ${SpectrumDispatchPolicy.maxActiveOrders})',
        style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
        info: 'You can carry up to 3 deliveries at once when they share a route. Follow the stops in the order shown.'),
      if (active.isEmpty) const Text('None. You are free for a new delivery.')
      else ...[
        _routeCard(active),
        for (final r in active) _activeCard(r),
      ],
    ]);

  @override
  Widget build(BuildContext context) {
    if (!loaded) {
      return Scaffold(appBar: AppBar(title: const Text('SmileYobu Rider')),
        body: const Center(child: CircularProgressIndicator()));
    }
    final online = RiderStateStore.isOnline(riderState, rider.id);
    final active = DispatchService.activeFor(rider.id, records);
    final pending = offers;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text('SmileYobu Rider · ${rider.name}'),
          actions: [
            IconButton(tooltip: 'Rider settings', icon: const Icon(Icons.settings_outlined), onPressed: _openSettings),
            const InfoButton('This is a preview on one phone: offers, earnings and chat are stored on this phone. '
                'Live dispatch across several phones comes with the Supabase connection.', title: 'About this preview'),
          ],
          bottom: TabBar(tabs: [
            Tab(text: pending.isEmpty ? 'Deliveries' : 'Deliveries (${pending.length} new)'),
            const Tab(text: 'Earnings'),
            const Tab(text: 'Statistics'),
          ]),
        ),
        body: TabBarView(children: [
          _deliveriesTab(online, active, pending),
          RiderEarningsPage(key: ValueKey('earnings-${rider.id}'), riderId: rider.id, embedded: true),
          const RiderDashboardPage(embedded: true),
        ]),
      ),
    );
  }
}

class _RejectDialog extends StatefulWidget {
  const _RejectDialog({this.before, required this.after});
  final double? before;
  final double after;
  @override
  State<_RejectDialog> createState() => _RejectDialogState();
}

class _RejectDialogState extends State<_RejectDialog> {
  String? reason;
  final other = TextEditingController();

  @override
  void dispose() {
    other.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = reason != null && (reason != 'Other' || other.text.trim().isNotEmpty);
    return AlertDialog(
      title: const Text('Decline this offer?'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Lowers your acceptance rate'),
        Text(widget.before == null ? '→ ${(widget.after * 100).round()}%'
            : '${(widget.before! * 100).round()}% → ${(widget.after * 100).round()}%',
          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
        const Text('A high acceptance rate is part of your performance review.', textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12)),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: reason,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Reason *', border: OutlineInputBorder()),
          items: _rejectionReasons.map((x) => DropdownMenuItem(value: x, child: Text(x, overflow: TextOverflow.ellipsis))).toList(),
          onChanged: (v) => setState(() => reason = v),
        ),
        if (reason == 'Other') ...[
          const SizedBox(height: 12),
          TextField(controller: other, maxLength: 200, onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Please specify *', border: OutlineInputBorder())),
        ],
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: ready ? () => Navigator.pop(context, reason == 'Other' ? 'Other: ${other.text.trim()}' : reason) : null,
          child: const Text('Decline offer'),
        ),
      ],
    );
  }
}

class RiderEarningsPage extends StatefulWidget {
  const RiderEarningsPage({super.key, required this.riderId, this.embedded = false});
  final String riderId;
  /// True when shown as a tab inside the rider hub.
  final bool embedded;
  @override
  State<RiderEarningsPage> createState() => _RiderEarningsPageState();
}

class _RiderEarningsPageState extends State<RiderEarningsPage> {
  String period = 'Today';
  RiderSummary? summary;

  @override
  void initState() {
    super.initState();
    LocalRequestService.changes.addListener(_load);
    FinanceLedger.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    LocalRequestService.changes.removeListener(_load);
    FinanceLedger.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final records = await LocalRequestService.recent();
    final ledger = await FinanceLedger.load();
    if (mounted) setState(() => summary = EarningsCalculator.rider(widget.riderId, records, ledger, period));
  }

  String _date(DateTime? d) {
    if (d == null) return '';
    final l = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final s = summary;
    Widget line(String label, String value, {bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(child: Text(label)),
        Text(value, style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.w500)),
      ]),
    );
    final scheme = Theme.of(context).colorScheme;
    final body = s == null ? const Center(child: CircularProgressIndicator()) : ListView(padding: const EdgeInsets.all(16), children: [
        DropdownButtonFormField<String>(
          initialValue: period,
          decoration: const InputDecoration(labelText: 'Period', border: OutlineInputBorder()),
          items: FinancePeriod.options.map((p) => DropdownMenuItem(value: p, child: Text(p))).toList(),
          onChanged: (v) { if (v != null) { setState(() => period = v); _load(); } },
        ),
        const SizedBox(height: 12),
        // High contrast: the theme's own text colour on the card, large figure.
        Card(child: Padding(padding: const EdgeInsets.all(20), child: Column(children: [
          Row(children: [
            Expanded(child: Text('TOTAL EARNINGS · ${period.toUpperCase()}',
              style: TextStyle(fontWeight: FontWeight.bold, color: scheme.onSurface, letterSpacing: 0.5))),
            const InfoButton('Earnings are your commission on each completed delivery. '
                'All cash you collect is handed in to SmileYobu, '
                'and your earnings are paid to you separately.', title: 'How earnings work'),
          ]),
          Align(alignment: Alignment.centerLeft, child: Text(gmd(s.earnings),
            style: TextStyle(fontSize: 44, fontWeight: FontWeight.w800, color: scheme.onSurface))),
          const Divider(height: 24),
          line('Completed deliveries', '${s.deliveries}'),
          line('Delivery commission', gmd(s.commission)),
        ]))),
        Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(children: [
          const Align(alignment: Alignment.centerLeft, child: Text('Cash (all time)', style: TextStyle(fontWeight: FontWeight.bold))),
          line('Cash collected from customers', gmd(s.cashCollectedAllTime)),
          line('Handed in to SmileYobu', gmd(s.remittedAllTime)),
          line('Still to hand in', gmd(s.cashToRemit), bold: true),
        ]))),
        Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(children: [
          const Align(alignment: Alignment.centerLeft, child: Text('Your pay (all time)', style: TextStyle(fontWeight: FontWeight.bold))),
          line('Earned', gmd(s.earnedAllTime)),
          line('Paid to you', gmd(s.paidOutAllTime)),
          line('Waiting to be paid', gmd(s.payoutPending), bold: true),
        ]))),
        const SizedBox(height: 8),
        Text('Deliveries', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
        if (s.lines.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('No completed deliveries in this period.')),
        for (final l in s.lines) Card(child: ListTile(
          title: Text('${l.reference} · ${gmd(l.total)}'),
          subtitle: Text('${l.route}\n${_date(l.completedAt)} · fee ${gmd(l.fee)} · commission ${gmd(l.commission)}'),
          isThreeLine: true,
        )),
      ]);
    if (widget.embedded) return body;
    return Scaffold(appBar: AppBar(title: Text('${SpectrumRiders.nameOf(widget.riderId)} · Earnings')), body: body);
  }
}

/// Small fixed map with the pickup, drop-off and the road route between them.
class OfferRouteMap extends StatefulWidget {
  const OfferRouteMap({super.key, required this.pickup, required this.drop, this.height = 150});
  final double height;
  final LatLng pickup, drop;
  @override
  State<OfferRouteMap> createState() => _OfferRouteMapState();
}

class _OfferRouteMapState extends State<OfferRouteMap> {
  late Future<List<LatLng>?> route = RoutingService.routePoints(widget.pickup, widget.drop);

  @override
  void didUpdateWidget(covariant OfferRouteMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pickup != widget.pickup || oldWidget.drop != widget.drop) {
      route = RoutingService.routePoints(widget.pickup, widget.drop);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<LatLng>?>(
    future: route,
    builder: (context, snapshot) {
      final roads = snapshot.data;
      final waiting = snapshot.connectionState != ConnectionState.done;
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(height: widget.height, child: IgnorePointer(child: SyMap(
          // Rebuilt once the route arrives so the view fits the whole route.
          key: ValueKey('${widget.pickup}-${widget.drop}-${roads?.length ?? 0}'),
          center: widget.pickup,
          zoom: 14,
          interactive: false,
          fitPoints: roads ?? [widget.pickup, widget.drop],
          lines: [
            if (roads != null) SyLine(roads, width: 4)
            // No route available: a dotted straight line, so it is clearly not the road.
            else if (!waiting) SyLine([widget.pickup, widget.drop], width: 3, dotted: true),
          ],
          markers: [
            SyMarker(widget.pickup, Icons.radio_button_checked, const Color(0xFFB45309), id: 'pickup'),
            SyMarker(widget.drop, Icons.place, const Color(0xFFB42318), id: 'drop'),
          ],
        ))),
      );
    },
  );
}

/// Map of the rider's position and all remaining stops, with the road route.
class StopsRouteMap extends StatefulWidget {
  const StopsRouteMap({super.key, required this.start, required this.stops});
  final LatLng start;
  final List<RouteStop> stops;
  @override
  State<StopsRouteMap> createState() => _StopsRouteMapState();
}

class _StopsRouteMapState extends State<StopsRouteMap> {
  late Future<List<LatLng>?> route = _load();

  Future<List<LatLng>?> _load() => RoutingService.routeThrough([widget.start, ...widget.stops.map((s) => s.point)]);

  String _signature(StopsRouteMap w) => '${w.start}|${w.stops.map((s) => s.key).join(',')}';

  @override
  void didUpdateWidget(covariant StopsRouteMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_signature(oldWidget) != _signature(widget)) route = _load();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<LatLng>?>(
    future: route,
    builder: (context, snapshot) {
      final roads = snapshot.data;
      final all = [widget.start, ...widget.stops.map((s) => s.point)];
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(height: 170, child: IgnorePointer(child: FlutterMap(
          key: ValueKey('${_signature(widget)}-${roads?.length ?? 0}'),
          options: MapOptions(
            initialCameraFit: CameraFit.bounds(bounds: LatLngBounds.fromPoints(roads ?? all),
              padding: const EdgeInsets.all(28), maxZoom: 16),
            interactionOptions: const InteractionOptions(flags: InteractiveFlag.none),
          ),
          children: [
            const SpectrumBaseLayer(),
            if (roads != null)
              PolylineLayer(polylines: [Polyline(points: roads, strokeWidth: 4, color: const Color(0xFF1656A0))])
            else if (snapshot.connectionState == ConnectionState.done)
              PolylineLayer(polylines: [Polyline(points: all, strokeWidth: 3,
                color: const Color(0xFF1656A0), pattern: const StrokePattern.dotted())]),
            MarkerLayer(markers: [
              Marker(point: widget.start, width: 30, height: 30,
                child: const CircleAvatar(backgroundColor: Color(0xFF1656A0),
                  child: Icon(Icons.two_wheeler, size: 16, color: Colors.white))),
              for (var i = 0; i < widget.stops.length; i++)
                Marker(point: widget.stops[i].point, width: 26, height: 26,
                  child: CircleAvatar(
                    backgroundColor: widget.stops[i].isPickup ? const Color(0xFFB45309) : const Color(0xFF187344),
                    child: Text('${i + 1}', style: const TextStyle(fontSize: 12, color: Colors.white, fontWeight: FontWeight.bold)))),
            ]),
          ],
        ))),
      );
    },
  );
}
