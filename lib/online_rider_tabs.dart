import 'dart:async';

import 'i18n/material.dart';

import 'finance_widgets.dart' show gmd;
import 'dispatch_money.dart' show MoneyHistory;
import 'info_button.dart';
import 'online_rider_delivery.dart';
import 'payday.dart';
import 'rider_trip.dart';
import 'stat_tile.dart';
import 'supabase/dispatch_server.dart';

/// Loads the rider's deliveries and statistics from the server; shared by
/// the Deliveries, Earnings and Statistics tabs. Refreshes every 30 seconds.
class _RiderOverview extends StatefulWidget {
  const _RiderOverview({required this.builder});
  final Widget Function(BuildContext context, List<Map<String, dynamic>> deliveries, Map<String, dynamic> stats) builder;

  @override
  State<_RiderOverview> createState() => _RiderOverviewState();
}

class _RiderOverviewState extends State<_RiderOverview> {
  Map<String, dynamic>? data;
  String? error;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 30), (_) => _load());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  /// Deliveries this rider was working on (to notice a cancellation) and those already announced.
  static final Set<String> _working = {};
  static final Set<String> _announced = {};

  Future<void> _load() async {
    try {
      final answer = await DispatchServer.riderOverview();
      if (mounted) setState(() { data = answer; error = null; });
      _noticeCancelled(DispatchServer.listOf(answer['deliveries']));
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  // A delivery that was current and now is cancelled or taken back: say so clearly,
  // instead of letting it just disappear from the screen.
  void _noticeCancelled(List<Map<String, dynamic>> rows) {
    final gone = <Map<String, dynamic>>[];
    for (final r in rows) {
      final id = '${r['delivery_id']}';
      if (_isCurrent(r)) {
        _working.add(id);
      } else if (_working.remove(id) && '${r['offer_status']}' != 'completed' && _announced.add(id)) {
        gone.add(r);
      }
    }
    if (gone.isEmpty || !mounted) return;
    final r = gone.first;
    final byCustomer = '${r['status']}' == 'cancelled';
    // One drop-off of a trip cancelled after collection: the rider still has the parcel (and maybe others).
    final onBoard = byCustomer && r['collected_at'] != null;
    showDialog<void>(context: context, builder: (dialog) => AlertDialog(
      icon: const Icon(Icons.cancel, color: Color(0xFFB42318), size: 40),
      title: Text('${r['reference']} was cancelled'),
      content: Text(onBoard
          ? 'This drop-off was cancelled. Do not deliver this package – ask Dispatch what to do with it.'
            '${RiderTrip.of(r)?.currentId == null ? '' : '\n\nContinue with your other drop-offs.'}'
          : byCustomer
          ? 'This delivery was cancelled. Do not go to the pickup and do not collect any money.\n\n'
            'You are free for a new delivery.'
          : 'SmileYobu Dispatch gave this delivery to someone else or took it back. Do not go to the pickup.\n\n'
            'You are free for a new delivery.'),
      actions: [FilledButton(onPressed: () => Navigator.pop(dialog), child: const Text('OK'))],
    ));
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    if (d == null) {
      return Center(child: error == null ? const CircularProgressIndicator()
          : Padding(padding: const EdgeInsets.all(24), child: Text(error!)));
    }
    return RefreshIndicator(
      onRefresh: _load,
      // Also lists inside tabs (one level down).
      notificationPredicate: (n) => n.depth <= 1,
      child: widget.builder(context, DispatchServer.listOf(d['deliveries']), DispatchServer.mapOrNull(d['stats']) ?? {}),
    );
  }
}

bool _isCurrent(Map<String, dynamic> r) =>
    '${r['offer_status']}' == 'accepted' && !const ['delivered', 'cancelled', 'returned'].contains('${r['status']}');

/// Finished by this rider (not one that was taken back and delivered by someone else).
bool _isDelivered(Map<String, dynamic> r) =>
    const ['delivered', 'returned', 'not_available'].contains('${r['status']}') && '${r['offer_status']}' == 'completed';

DateTime? _deliveredAt(Map<String, dynamic> r) => DateTime.tryParse('${_endedAt(r) ?? ''}')?.toLocal();

/// Delivered, or given back to the sender.
Object? _endedAt(Map<String, dynamic> r) => r['delivered_at'] ??
    (r['parcel'] is Map ? (r['parcel'] as Map)['returned_at'] ?? (r['parcel'] as Map)['handed_back_at'] : null);

Widget _title(BuildContext context, String text, {String? info}) => Padding(
  padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
  child: info == null
      ? Text(text, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold))
      : InfoHeading(text, info: info, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
);

/// Opens a delivery; for a trip under way, the drop-off to do now.
void _openJob(BuildContext context, RiderJob job) {
  final wanted = job.rows.any(_isCurrent) ? job.trip?.currentId : null;
  final match = job.rows.where((r) => '${r['delivery_id']}' == wanted).toList();
  final r = match.isEmpty ? job.first : match.first;
  Navigator.push(context, MaterialPageRoute(
    builder: (_) => RiderDeliveryPage(deliveryId: '${r['delivery_id']}', initial: r)));
}

/// Deliveries tab: the current delivery first, then past deliveries.
class RiderDeliveriesTab extends StatelessWidget {
  const RiderDeliveriesTab({super.key});

  /// All drop-offs of one trip in one line.
  Widget _tripRow(BuildContext context, RiderJob job) {
    final trip = job.trip!;
    final r = job.first;
    final released = '${r['offer_status']}' == 'released';
    final done = job.rows.where((x) => '${x['status']}' == 'delivered').length;
    final open = !released && job.rows.any(_isCurrent);
    final text = released ? 'Cancelled or taken back'
        : open ? 'Drop-off ${trip.current?['stop'] ?? trip.stop} of ${trip.count} next · $done delivered'
        : '$done of ${trip.count} delivered';
    final expected = (r['trip_earnings_gmd'] as num?) ?? 0;
    final last = job.rows.last;
    return Card(child: ListTile(
      leading: Icon(released ? Icons.cancel_outlined : open ? Icons.two_wheeler : Icons.check_circle,
        color: released ? Colors.grey : open ? const Color(0xFFB45309) : Colors.green.shade700),
      title: Text('Trip · ${trip.count} drop-offs · ${gmd(released ? 0 : open ? expected : job.pay)}',
        style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text('${r['pickup_label'] ?? ''} → ${[for (final s in trip.stops) s['recipient_name'] ?? ''].join(', ')}\n'
          '$text · ${riderDate(_endedAt(last) ?? _endedAt(r) ?? r['accepted_at'])}',
        maxLines: 3, overflow: TextOverflow.ellipsis),
      isThreeLine: true,
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _openJob(context, job),
    ));
  }

  Widget _row(BuildContext context, Map<String, dynamic> r) {
    final status = '${r['status']}';
    final released = '${r['offer_status']}' == 'released';
    final color = _isDelivered(r) ? Colors.green.shade700
        : released || status == 'cancelled' ? Colors.grey : const Color(0xFFB45309);
    return Card(child: ListTile(
      leading: Icon(_isDelivered(r) ? Icons.check_circle : released || status == 'cancelled' ? Icons.cancel_outlined : Icons.two_wheeler,
        color: color),
      title: Text('${r['reference']} · ${gmd(_isCurrent(r) ? (r['rider_earnings_gmd'] as num?) ?? 0 : RiderPay.of(r))}',
        style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text('${r['pickup_label'] ?? ''} → ${r['destination_label'] ?? ''}\n'
          '${released ? 'Cancelled or taken back' : '${(r['parcel'] as Map?)?['phase']}' == 'handed_back' ? 'Given back · the sender must confirm' : RiderStages.label(status)}'
          ' · ${riderDate(_endedAt(r) ?? r['accepted_at'])}',
        maxLines: 3, overflow: TextOverflow.ellipsis),
      isThreeLine: true,
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.push(context, MaterialPageRoute(
        builder: (_) => RiderDeliveryPage(deliveryId: '${r['delivery_id']}', initial: r))),
    ));
  }

  Widget _list(BuildContext context, List<RiderJob> jobs, String empty) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      if (jobs.isEmpty) Padding(padding: const EdgeInsets.all(8), child: Text(empty)),
      for (final j in jobs) j.trip == null ? _row(context, j.first) : _tripRow(context, j),
    ],
  );

  @override
  Widget build(BuildContext context) => _RiderOverview(builder: (context, deliveries, stats) {
    // A trip stays under Current until all its drop-offs are finished.
    final jobs = RiderJob.group(deliveries);
    final current = jobs.where((j) => j.rows.any(_isCurrent)).toList();
    final past = jobs.where((j) => !j.rows.any(_isCurrent)).toList();
    return DefaultTabController(
      length: 2,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: _title(context, 'Deliveries')),
        TabBar(tabs: [
          Tab(text: 'Current (${current.length})'),
          Tab(text: 'Past (${past.length})'),
        ]),
        Expanded(child: TabBarView(children: [
          _list(context, current, 'No current delivery.'),
          _list(context, past, 'No past deliveries yet.'),
        ])),
      ]),
    );
  });
}

/// Earnings tab: what the rider earned in a period, delivery by delivery.
class RiderEarningsTab extends StatefulWidget {
  const RiderEarningsTab({super.key});
  @override
  State<RiderEarningsTab> createState() => _RiderEarningsTabState();
}

class _RiderEarningsTabState extends State<RiderEarningsTab> {
  String period = 'Today';
  static const periods = ['Today', 'Last 7 days', 'This month'];

  bool _inPeriod(DateTime? t) {
    if (t == null) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return switch (period) {
      'Today' => !t.isBefore(today),
      'Last 7 days' => !t.isBefore(today.subtract(const Duration(days: 6))),
      _ => t.year == now.year && t.month == now.month,
    };
  }

  @override
  Widget build(BuildContext context) => _RiderOverview(builder: (context, deliveries, stats) {
    final done = deliveries.where((r) => _isDelivered(r) && _inPeriod(_deliveredAt(r))).toList();
    final total = RiderPay.round(done.fold<num>(0, (sum, r) => sum + RiderPay.of(r)));
    final jobs = RiderJob.group(done);
    final cash = done.where((r) => r['paid_via'] == 'cash').fold<num>(0, (sum, r) => sum + ((r['fee_gmd'] as num?) ?? 0));
    return ListView(padding: const EdgeInsets.all(16), children: [
      _title(context, 'Earnings', info: 'With your own motorbike or bicycle you earn 85% of the delivery charge; with a SmileYobu motorbike 30%. '
          'If a package goes back to the sender, SmileYobu pays you the same share of the normal price for the ride back. '
          'Hand in all the cash you collected to SmileYobu every day. Your earnings are paid to you separately, on the last day of each month. If that day is a weekend or a public holiday, bank accounts are paid on the last working day before.'),
      const _RiderMoneyCard(),
      Padding(padding: const EdgeInsets.fromLTRB(4, 8, 4, 0), child: Text('Next payday: ${Payday.day} ${Payday.month}',
        style: const TextStyle(fontWeight: FontWeight.w600))),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: [
        for (final p in periods) ChoiceChip(label: Text(p), selected: period == p, onSelected: (_) => setState(() => period = p)),
      ]),
      const SizedBox(height: 12),
      Card(child: Padding(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('TOTAL EARNINGS · ${period.toUpperCase()}', style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.5)),
        Text(gmd(total), style: const TextStyle(fontSize: 48, fontWeight: FontWeight.w800)),
        Text('${done.length} completed deliver${done.length == 1 ? 'y' : 'ies'}'),
        if (cash > 0) Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('Cash collected in this period: ${gmd(cash)} (to hand in)',
            style: const TextStyle(color: Color(0xFF806000), fontWeight: FontWeight.w600)),
        ),
      ]))),
      for (final j in jobs) Card(child: ListTile(
        title: Text('${j.trip == null ? '${j.first['reference']}' : 'Trip · ${j.trip!.count} drop-offs'} · ${gmd(j.pay)}'),
        subtitle: Text('${riderDate(_endedAt(j.rows.last))} · '
            '${j.trip == null && j.first['status'] != 'delivered' ? 'returned to the sender'
                : '${j.trip == null ? 'delivery charge' : 'price of the trip'} ${gmd(j.trip?.total ?? (j.first['fee_gmd'] as num?) ?? 0)}'}'
            '${j.first['paid_via'] == 'cash' ? ' · cash' : ''}'),
        onTap: () => _openJob(context, j),
      )),
      if (done.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('No completed deliveries in this period.')),
    ]);
  });
}

/// Statistics tab: offers, acceptance and completed deliveries.
class RiderStatsTab extends StatelessWidget {
  const RiderStatsTab({super.key});

  @override
  Widget build(BuildContext context) => _RiderOverview(builder: (context, deliveries, stats) {
    int n(String key) => (stats[key] as num?)?.toInt() ?? 0;
    final answered = n('offered_30d');
    final rate = answered == 0 ? null : (n('accepted_30d') * 100 / answered).round();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    int completedSince(DateTime from) =>
        deliveries.where((r) => _isDelivered(r) && !(_deliveredAt(r)?.isBefore(from) ?? true)).length;
    void requests(String show, String period) => Navigator.push(context, MaterialPageRoute<void>(
      builder: (_) => _RiderRequestsPage(show: show, period: period)));
    void completed(String period) => Navigator.push(context, MaterialPageRoute<void>(
      builder: (_) => _RiderCompletedPage(period: period)));
    return ListView(padding: const EdgeInsets.all(16), children: [
      _title(context, 'Statistics', info: 'Tap a card to see what is behind the number. '
          'Acceptance rate: the share of requests you accepted in the last 30 days. Among riders near the pickup, the one with the higher rate is asked first. Requests you missed without internet do not count. '
          'Completed counts every package, so one trip with 3 drop-offs is 1 request and 3 packages.'),
      StatGrid(tiles: [
        StatTile(label: 'Acceptance (30 days)', value: rate == null ? '–' : '$rate%', icon: Icons.thumb_up_alt_outlined,
          colors: rate == null || rate >= 80 ? StatColors.green : StatColors.red,
          onTap: () => requests('All', '30 days')),
        StatTile(label: 'Completed today', value: '${completedSince(today)}', icon: Icons.check_circle_outline,
          colors: StatColors.blue, onTap: () => completed('Today')),
        StatTile(label: 'Completed, 7 days', value: '${completedSince(today.subtract(const Duration(days: 6)))}',
          icon: Icons.inventory_2_outlined, colors: StatColors.teal, onTap: () => completed('7 days')),
        StatTile(label: 'Rating (${n('ratings')} ratings)',
          value: stats['avg_rating'] is num ? '${stats['avg_rating']} ★' : '–',
          icon: Icons.star_outline, colors: StatColors.yellow,
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const _RiderRatingsPage()))),
        StatTile(label: 'Offers today', value: '${n('offered_today')}', icon: Icons.inbox_outlined, colors: StatColors.blue,
          onTap: () => requests('All', 'Today')),
        StatTile(label: 'Declined (30 days)', value: '${n('declined_30d')}', icon: Icons.cancel_outlined, colors: StatColors.orange,
          onTap: () => requests('Declined', '30 days')),
        StatTile(label: 'Missed (30 days)', value: '${n('missed_30d')}', icon: Icons.timer_off_outlined, colors: StatColors.red,
          onTap: () => requests('Missed', '30 days')),
      ]),
    ]);
  });
}

const _dayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// "Today", "Yesterday" or "Monday 21/12".
String _dayTitle(DateTime? t) {
  if (t == null) return '';
  final now = DateTime.now();
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inHours / 24;
  if (days.round() == 0) return 'Today';
  if (days.round() == 1) return 'Yesterday';
  return '${_dayNames[t.weekday - 1]} ${t.day.toString().padLeft(2, '0')}/${t.month.toString().padLeft(2, '0')}';
}

/// Entries under a heading for each day, so a long list stays easy to read.
List<Widget> _byDay<T>(List<T> items, DateTime? Function(T) at, Widget Function(T) row) {
  final out = <Widget>[];
  String? last;
  for (final x in items) {
    final day = _dayTitle(at(x));
    if (day != last) {
      out.add(Padding(padding: const EdgeInsets.fromLTRB(4, 14, 4, 4),
        child: Text(day, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold))));
      last = day;
    }
    out.add(row(x));
  }
  return out;
}

const _statPeriods = ['Today', '7 days', '30 days'];

bool _inStatPeriod(DateTime? t, String period) {
  if (t == null) return false;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return !t.isBefore(switch (period) {
    'Today' => today,
    '7 days' => today.subtract(const Duration(days: 6)),
    _ => now.subtract(const Duration(days: 30)),
  });
}

Widget _choices(List<String> all, String chosen, ValueChanged<String> onChanged) => Wrap(spacing: 8, children: [
  for (final p in all) ChoiceChip(label: Text(p), selected: p == chosen, onSelected: (_) => onChanged(p)),
]);

/// Statistics → "Completed": what the rider delivered or brought back; tap one for all details.
class _RiderCompletedPage extends StatefulWidget {
  const _RiderCompletedPage({required this.period});
  final String period;
  @override
  State<_RiderCompletedPage> createState() => _RiderCompletedPageState();
}

class _RiderCompletedPageState extends State<_RiderCompletedPage> {
  late String period = widget.period;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Completed')),
    body: _RiderOverview(builder: (context, deliveries, stats) {
      final done = deliveries.where((r) => _isDelivered(r) && _inStatPeriod(_deliveredAt(r), period)).toList();
      final jobs = RiderJob.group(done);
      DateTime? at(RiderJob j) => _deliveredAt(j.rows.last) ?? _deliveredAt(j.first);
      jobs.sort((a, b) => (at(b) ?? DateTime(2000)).compareTo(at(a) ?? DateTime(2000)));
      final earned = RiderPay.round(jobs.fold<num>(0, (sum, j) => sum + j.pay));
      const tab = RiderDeliveriesTab();
      return ListView(padding: const EdgeInsets.all(16), children: [
        _choices(_statPeriods, period, (p) => setState(() => period = p)),
        const SizedBox(height: 8),
        Text('${done.length} ${done.length == 1 ? 'package' : 'packages'} in ${jobs.length} ${jobs.length == 1 ? 'job' : 'jobs'}'
            ' · you earned ${gmd(earned)}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        if (jobs.isEmpty) const Padding(padding: EdgeInsets.only(top: 24), child: Text('Nothing completed in this period.')),
        ..._byDay(jobs, at, (j) => j.trip == null ? tab._row(context, j.first) : tab._tripRow(context, j)),
      ]);
    }),
  );
}

/// Statistics → requests: accepted, declined and missed, with the reason and what they were worth.
class _RiderRequestsPage extends StatefulWidget {
  const _RiderRequestsPage({required this.show, required this.period});
  final String show, period;
  @override
  State<_RiderRequestsPage> createState() => _RiderRequestsPageState();
}

class _RiderRequestsPageState extends State<_RiderRequestsPage> {
  late String show = widget.show, period = widget.period;
  List<Map<String, dynamic>>? offers;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await DispatchServer.riderStatisticsLists();
      if (mounted) setState(() { offers = DispatchServer.listOf(d['offers']); error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  static DateTime? _at(Map<String, dynamic> o) => DateTime.tryParse('${o['offered_at'] ?? ''}')?.toLocal();
  static String _kind(Map<String, dynamic> o) => switch ('${o['status']}') {
    'accepted' || 'completed' || 'released' => 'Accepted',
    'rejected' => 'Declined',
    'expired' => 'Missed',
    _ => 'Other',
  };

  Widget _row(Map<String, dynamic> o) {
    final kind = _kind(o);
    final (icon, color) = switch (kind) {
      'Accepted' => (Icons.check_circle, const Color(0xFF187344)),
      'Declined' => (Icons.cancel_outlined, const Color(0xFFA34A16)),
      'Missed' => (Icons.timer_off_outlined, const Color(0xFFB42318)),
      _ => (Icons.undo, Colors.grey),
    };
    final drops = (o['drop_areas'] is List ? o['drop_areas'] as List : const []).map((e) => '${e ?? ''}').where((e) => e.isNotEmpty).toList();
    final reason = '${o['reason'] ?? ''}'.trim();
    final text = switch (kind) {
      'Accepted' => o['status'] == 'released' ? 'Accepted · later cancelled or taken back' : 'Accepted',
      'Declined' => reason.isEmpty ? 'You declined' : 'You declined: $reason',
      'Missed' => 'No answer in time',
      _ => o['status'] == 'pending' ? 'Waiting for your answer' : 'No longer available',
    };
    final id = '${o['delivery_id'] ?? ''}';
    final t = _at(o);
    return Card(child: ListTile(
      leading: Icon(icon, color: color),
      title: Text('${o['pickup_area'] ?? 'Pickup'} → ${drops.join(', ')}', style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text('$text\n${t == null ? '' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} · '}'
          '${o['km'] is num ? '${(o['km'] as num).toStringAsFixed(1)} km · ' : ''}'
          '${drops.length > 1 ? '${drops.length} drop-offs · ' : ''}${kind == 'Accepted' ? 'earnings' : 'you would have earned'} '
          '${gmd((o['earnings_gmd'] as num?) ?? 0)}'),
      isThreeLine: true,
      trailing: id.isEmpty ? null : const Icon(Icons.chevron_right),
      onTap: id.isEmpty ? null : () => Navigator.push(context, MaterialPageRoute<void>(
        builder: (_) => RiderDeliveryPage(deliveryId: id))),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final all = offers;
    final inPeriod = [for (final o in all ?? const <Map<String, dynamic>>[])
      if (period == 'Today' ? o['today'] == true : _kind(o) != 'Other' && _inStatPeriod(_at(o), period)) o];
    final list = inPeriod.where((o) => show == 'All' || _kind(o) == show).toList();
    int count(String k) => inPeriod.where((o) => _kind(o) == k).length;
    final answered = count('Accepted') + count('Declined') + count('Missed');
    return Scaffold(
      appBar: AppBar(title: const Text('Delivery requests')),
      body: RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(16), children: [
        _choices(_statPeriods, period, (p) => setState(() => period = p)),
        _choices(const ['All', 'Accepted', 'Declined', 'Missed'], show, (p) => setState(() => show = p)),
        const SizedBox(height: 8),
        if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
        if (all == null && error == null) const LinearProgressIndicator(),
        if (all != null) Text('${count('Accepted')} accepted · ${count('Declined')} declined · ${count('Missed')} missed'
            '${answered == 0 ? '' : ' · ${(count('Accepted') * 100 / answered).round()}% accepted'}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        if (all != null && list.isEmpty) const Padding(padding: EdgeInsets.only(top: 24), child: Text('Nothing here in this period.')),
        ..._byDay(list, _at, _row),
      ])),
    );
  }
}

/// Statistics → rating: every rating with the stars and what the customer wrote.
class _RiderRatingsPage extends StatefulWidget {
  const _RiderRatingsPage();
  @override
  State<_RiderRatingsPage> createState() => _RiderRatingsPageState();
}

class _RiderRatingsPageState extends State<_RiderRatingsPage> {
  late Future<Map<String, dynamic>> lists = DispatchServer.riderStatisticsLists();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Ratings')),
    body: FutureBuilder<Map<String, dynamic>>(future: lists, builder: (context, snapshot) {
      if (snapshot.hasError) return Padding(padding: const EdgeInsets.all(24), child: Text(DispatchServer.friendly(snapshot.error!)));
      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
      final rows = DispatchServer.listOf(snapshot.data!['ratings']);
      return ListView(padding: const EdgeInsets.all(16), children: [
        for (var n = 5; n >= 1; n--) Text('${'★' * n}${'☆' * (5 - n)}   ${rows.where((r) => r['stars'] == n).length}',
          style: const TextStyle(fontSize: 16, color: Color(0xFF806000), fontWeight: FontWeight.w600)),
        if (rows.isEmpty) const Padding(padding: EdgeInsets.only(top: 24), child: Text('No ratings yet.')),
        ..._byDay(rows, (r) => DateTime.tryParse('${r['rated_at'] ?? ''}')?.toLocal(), (r) {
          final stars = ((r['stars'] as num?) ?? 0).toInt().clamp(0, 5);
          final comment = '${r['comment'] ?? ''}'.trim();
          return Card(child: ListTile(
            title: Text('${'★' * stars}${'☆' * (5 - stars)}', style: const TextStyle(color: Color(0xFF806000), fontSize: 20)),
            subtitle: Text('${comment.isEmpty ? 'No comment' : comment}\n${r['reference']} · ${r['drop_area'] ?? ''}'),
            isThreeLine: true,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(
              builder: (_) => RiderDeliveryPage(deliveryId: '${r['delivery_id']}'))),
          ));
        }),
      ]);
    }),
  );
}

/// Rider: cash still to hand in, and earnings SmileYobu still owes (all time).
class _RiderMoneyCard extends StatefulWidget {
  const _RiderMoneyCard();
  @override
  State<_RiderMoneyCard> createState() => _RiderMoneyCardState();
}

class _RiderMoneyCardState extends State<_RiderMoneyCard> {
  late Future<Map<String, dynamic>> money = DispatchServer.riderMoney();

  static num _n(Object? v) => v is num ? v : num.tryParse('${v ?? ''}') ?? 0;

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
    future: money,
    builder: (context, snapshot) {
      final m = snapshot.data;
      if (m == null) {
        return snapshot.hasError ? const SizedBox.shrink() : const LinearProgressIndicator();
      }
      final cash = _n(m['cash_to_hand_in']), owed = _n(m['owed']);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        StatGrid(tiles: [
          StatTile(label: 'Cash to hand in', value: gmd(cash), icon: Icons.payments_outlined,
            colors: cash > 0 ? StatColors.yellow : StatColors.green),
          StatTile(label: 'Owed to you', value: gmd(owed), icon: Icons.account_balance_wallet_outlined,
            colors: StatColors.green),
        ]),
        if (_n(m['goods_back']) > 0) Padding(padding: const EdgeInsets.only(top: 6),
          child: Text('${gmd(_n(m['goods_back']))} of this is for goods that a customer did not pay back.')),
        Align(alignment: Alignment.centerRight, child: TextButton(
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('Cash and pay history')),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              Text('Cash collected ${gmd(_n(m['cash_collected']))} · handed in ${gmd(_n(m['handed_in']))}\n'
                  'Earned ${gmd(_n(m['earned']))} · paid to you ${gmd(_n(m['paid_out']))}'),
              const SizedBox(height: 8),
              MoneyHistory(items: DispatchServer.listOf(m['history'])),
            ]),
          ))),
          child: const Text('Cash and pay history'),
        )),
      ]);
    },
  );
}
