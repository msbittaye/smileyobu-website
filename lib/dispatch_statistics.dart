import 'package:flutter/material.dart';

import 'finance_widgets.dart' show gmd;
import 'info_button.dart';
import 'online_bookings_page.dart' show DispatchBookingList;
import 'stat_tile.dart';
import 'supabase/dispatch_server.dart';

/// Dispatch: how the business is doing in a period – deliveries, returns, money, times,
/// ratings, cancellations, riders and areas. All figures come from the server.
class DispatchStatisticsPage extends StatefulWidget {
  const DispatchStatisticsPage({super.key});
  @override
  State<DispatchStatisticsPage> createState() => _DispatchStatisticsPageState();
}

class _DispatchStatisticsPageState extends State<DispatchStatisticsPage> {
  static const periods = ['Today', '7 days', '30 days', 'This month', 'Last month'];
  String period = '7 days';
  late DateTime from, to;
  Map<String, dynamic>? data;
  String? error;
  bool loading = false;
  int _request = 0;

  /// The Gambia is on UTC all year, so "today" is the UTC date there.
  static DateTime get _today {
    final now = DateTime.now().toUtc();
    return DateTime(now.year, now.month, now.day);
  }

  @override
  void initState() {
    super.initState();
    _choose('7 days');
  }

  void _choose(String p) {
    final t = _today;
    period = p;
    // Only local variables can take two values at once.
    final (first, last) = switch (p) {
      'Today' => (t, t),
      '30 days' => (DateTime(t.year, t.month, t.day - 29), t),
      'This month' => (DateTime(t.year, t.month, 1), t),
      'Last month' => (DateTime(t.year, t.month - 1, 1), DateTime(t.year, t.month, 0)),
      _ => (DateTime(t.year, t.month, t.day - 6), t),
    };
    from = first;
    to = last;
    _load();
  }

  Future<void> _dates() async {
    final t = _today;
    final r = await showDateRangePicker(context: context, firstDate: DateTime(2026, 11), lastDate: t,
      initialDateRange: DateTimeRange(start: from.isBefore(DateTime(2026, 11)) ? DateTime(2026, 11) : from, end: to));
    if (r == null || !mounted) return;
    period = 'Dates';
    from = r.start;
    to = r.end;
    await _load();
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() => loading = true);
    try {
      final d = await DispatchServer.statistics(from, to);
      if (mounted && request == _request) setState(() { data = d; error = null; });
    } catch (e) {
      if (mounted && request == _request) setState(() { error = DispatchServer.friendly(e); data = null; });
    } finally {
      if (mounted && request == _request) setState(() => loading = false);
    }
  }

  static String _day(DateTime d) => '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
  static num _n(Map<String, dynamic> m, String key) => (m[key] as num?) ?? 0;
  static String _percent(num part, num whole) => whole == 0 ? '–' : '${(part / whole * 100).round()}%';
  static String _minutes(Object? v) => v is! num ? '–' : v < 60 ? '$v min' : '${v ~/ 60} h ${(v % 60).toInt()} min';

  @override
  Widget build(BuildContext context) {
    final d = data;
    return Scaffold(
      appBar: AppBar(title: const Text('Statistics')),
      body: RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(16), children: [
        Wrap(spacing: 8, children: [
          for (final p in periods) ChoiceChip(label: Text(p), selected: period == p, onSelected: (_) => _choose(p)),
          ChoiceChip(label: const Text('Choose dates…'), selected: period == 'Dates', onSelected: (_) => _dates()),
        ]),
        const SizedBox(height: 4),
        Text(from == to ? _day(from) : '${_day(from)} – ${_day(to)}', style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        if (loading) const LinearProgressIndicator(),
        if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
        if (d != null) ..._content(d),
      ])),
    );
  }

  List<Widget> _content(Map<String, dynamic> d) {
    final now = DispatchServer.mapOrNull(d['now']) ?? const <String, dynamic>{};
    final before = DispatchServer.mapOrNull(d['before']) ?? const <String, dynamic>{};
    final open = DispatchServer.mapOrNull(d['open']) ?? const <String, dynamic>{};
    num n(String key) => _n(now, key);
    final delivered = n('delivered'), returned = n('returned');
    final income = n('income'), riderPay = n('rider_pay');
    final riders = DispatchServer.listOf(d['riders']);
    return [
      StatGrid(tiles: [
        StatTile(label: 'Bookings', value: '${n('bookings')}', icon: Icons.inbox_outlined, colors: StatColors.blue,
          onTap: () => _open('Bookings', 'bookings')),
        StatTile(label: 'Packages delivered', value: '$delivered', icon: Icons.check_circle_outline, colors: StatColors.green,
          onTap: () => _open('Packages delivered', 'delivered')),
        StatTile(label: 'Packages returned', value: '$returned', icon: Icons.assignment_return_outlined, colors: StatColors.red,
          onTap: () => _open('Packages returned', 'returned')),
        StatTile(label: 'Cancelled', value: '${n('cancelled')}', icon: Icons.cancel_outlined, colors: StatColors.orange,
          onTap: () => _open('Cancelled', 'cancelled')),
        StatTile(label: 'Income', value: gmd(income), icon: Icons.payments_outlined, colors: StatColors.teal,
          onTap: () => _open('Income: delivered and returned', 'finished')),
        StatTile(label: 'SmileYobu keeps', value: gmd(income - riderPay), icon: Icons.savings_outlined, colors: StatColors.yellow,
          onTap: () => _open('Delivered and returned', 'finished')),
      ]),
      _section('Compared with the period before', 'The same number of days just before the dates above.', [
        for (final (label, key) in const [('Bookings', 'bookings'), ('Delivered', 'delivered'), ('Returned', 'returned')])
          _line(label, '${n(key)}', note: 'before: ${_n(before, key)}'),
        _line('Income', gmd(income), note: 'before: ${gmd(_n(before, 'income'))}'),
      ]),
      _section('Returns and second tries', 'A return is free for the sender. SmileYobu pays the rider for the ride back. '
          '"Reached the receiver" is the share of finished packages that reached the receiver.', [
        _line('Reached the receiver', _percent(delivered, delivered + returned)),
        _line('Receiver not available', '${n('not_available')}',
          onTap: () => _open('Receiver not available', 'not_available')),
        _line('Second tries', '${n('second_tries')}', note: '${n('second_delivered')} delivered · ${n('second_failed')} failed',
          onTap: () => _open('Second tries', 'second_tries')),
        _line('Returned to the sender', '$returned', note: _percent(returned, delivered + returned),
          onTap: () => _open('Packages returned', 'returned')),
        _line('Cost of the rides back', gmd(n('return_cost')), strong: true),
        _line('Coming back right now', '${_n(open, 'returning')}',
          onTap: () => _open('Coming back right now', 'returning')),
        _line('Waiting for the sender to confirm', '${_n(open, 'to_confirm')}',
          onTap: () => _open('Waiting for the sender to confirm', 'to_confirm')),
        _line('Owed by senders (all time)', gmd(_n(open, 'owed')),
          onTap: () => _open('Owed by senders', 'owed')),
      ]),
      _section('Money', 'Income = the price of delivered and returned packages and second tries, without what is still owed. '
          'What SmileYobu keeps must still cover fuel, maintenance, payment fees and other costs. It is not profit.', [
        _line('Income', gmd(income)),
        _line('Riders earn', gmd(riderPay), note: 'includes ${gmd(n('return_cost'))} for rides back'),
        _line('SmileYobu keeps', gmd(income - riderPay), strong: true),
        _line('Average income per package', delivered + returned == 0 ? '–' : gmd((income / (delivered + returned)).round())),
        _line('Cash', gmd(n('cash_income')), note: _percent(n('cash_income'), income)),
        _line('Mobile money', gmd(n('mobile_income')), note: _percent(n('mobile_income'), income)),
        _line('Bank Card', gmd(n('card_income')), note: _percent(n('card_income'), income)),
      ]),
      _section('Bookings and customers', 'A trip with several drop-offs is one booking.', [
        _line('With several drop-offs', '${n('trips')}',
          onTap: () => _open('With several drop-offs', 'trips')),
        _line('Scheduled for later', '${n('scheduled')}',
          onTap: () => _open('Scheduled for later', 'scheduled')),
        _line('Customers who booked', '${n('customers')}', note: '${n('new_customers')} new'),
        _line('Kilometres', '${n('km')} km'),
      ]),
      _section('Service', 'The usual time: half of the deliveries were faster, half slower. '
          'Trips with several drop-offs and second tries are left out of the delivery time.', [
        _line('Usual time to find a rider', _minutes(now['find_minutes'])),
        _line('Usual time from pickup to delivery', _minutes(now['delivery_minutes'])),
        _line('Requests accepted by riders', _percent(n('offers_accepted'), n('offers')), note: '${n('offers_accepted')} of ${n('offers')}'),
        _line('Customer rating', now['rating'] is num ? '${now['rating']} ★' : '–',
          note: '${n('ratings')} ratings · ${n('low_ratings')} with 3 stars or less',
          onTap: () => _open('Ratings', 'ratings')),
      ]),
      _section('Cancelled bookings', 'A person can give more than one reason, so the reasons can add up to more than the cancellations.', [
        _line('By the customer', '${n('cancelled_customer')}',
          onTap: () => _open('Cancelled by the customer', 'cancelled_customer')),
        _line('By Dispatch', '${n('cancelled_dispatch')}',
          onTap: () => _open('Cancelled by Dispatch', 'cancelled_dispatch')),
        _line('Not paid in time', '${n('cancelled_unpaid')}',
          onTap: () => _open('Not paid in time', 'cancelled_unpaid')),
        _line('Sender not at the pickup', '${n('cancelled_no_show')}',
          onTap: () => _open('Sender not at the pickup', 'cancelled_no_show')),
        if (DispatchServer.listOf(d['reasons']).isNotEmpty) const Padding(padding: EdgeInsets.only(top: 8),
          child: Text('Reasons given', style: TextStyle(fontWeight: FontWeight.w600))),
        for (final r in DispatchServer.listOf(d['reasons'])) _line('${r['name']}', '${r['count']}'),
      ]),
      _section('Riders', 'Requests accepted: how many of the requests sent to the rider were accepted.', [
        if (riders.isEmpty) const Text('No rider worked in this period.'),
        for (final r in riders) ListTile(
          contentPadding: EdgeInsets.zero, dense: true,
          title: Text('${r['name'] ?? 'Rider'}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          subtitle: Text('${r['delivered']} delivered · ${r['returned']} returned · '
              '${_percent(_n(r, 'accepted'), _n(r, 'offers'))} accepted'
              '${r['rating'] is num ? ' · ${r['rating']} ★' : ''}'),
          trailing: Text(gmd(_n(r, 'earned')), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          onTap: () => _open('${r['name'] ?? 'Rider'}', 'rider', riderId: '${r['rider_id']}')),
      ]),
      _section('Busiest places and times', 'Number of bookings (pickups and hours) and packages (drop-offs). Hours in Gambian time.', [
        for (final (title, key) in const [('Pickups', 'pickup_areas'), ('Drop-offs', 'drop_areas'), ('Hours', 'hours')]) ...[
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
          if (DispatchServer.listOf(d[key]).isEmpty) const Text('–'),
          for (final r in DispatchServer.listOf(d[key])) _line('${r['name']}', '${r['count']}'),
        ],
      ]),
    ];
  }

  Widget _section(String title, String info, List<Widget> children) => Card(
    margin: const EdgeInsets.only(top: 12),
    child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      InfoHeading(title, info: info, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
      ...children,
    ])),
  );

  Widget _line(String label, String value, {String? note, bool strong = false, VoidCallback? onTap}) => InkWell(onTap: onTap, child: Padding(
    padding: EdgeInsets.symmetric(vertical: onTap == null ? 4 : 8),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: Text(label, style: TextStyle(fontWeight: strong ? FontWeight.bold : null))),
      const SizedBox(width: 12),
      Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text(value, style: TextStyle(fontWeight: strong ? FontWeight.w800 : FontWeight.w600)),
        if (note != null) Text(note, textAlign: TextAlign.end, style: Theme.of(context).textTheme.bodySmall),
      ])),
      if (onTap != null) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.chevron_right, size: 20)),
    ]),
  ));

  /// The bookings behind a number.
  void _open(String title, String kind, {String? riderId}) => Navigator.push(context, MaterialPageRoute<void>(
    builder: (_) => _StatisticsListPage(title: title, kind: kind, from: from, to: to, riderId: riderId)));
}

class _StatisticsListPage extends StatefulWidget {
  const _StatisticsListPage({required this.title, required this.kind, required this.from, required this.to, this.riderId});
  final String title, kind;
  final DateTime from, to;
  final String? riderId;
  @override
  State<_StatisticsListPage> createState() => _StatisticsListPageState();
}

class _StatisticsListPageState extends State<_StatisticsListPage> {
  List<Map<String, dynamic>>? rows;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await DispatchServer.statisticsList(widget.kind, widget.from, widget.to, riderId: widget.riderId);
      if (mounted) setState(() { rows = d; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = rows;
    final day = _DispatchStatisticsPageState._day;
    // These show what is open now, whatever the dates.
    final now = const ['returning', 'to_confirm', 'owed'].contains(widget.kind);
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: error != null ? Padding(padding: const EdgeInsets.all(24), child: Text(error!))
          : list == null ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(onRefresh: _load, child: DispatchBookingList(rows: list,
              wholeTrips: const ['bookings', 'trips', 'scheduled'].contains(widget.kind), header: [
              Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: Text(
                '${now ? 'All open now' : widget.from == widget.to ? day(widget.from) : '${day(widget.from)} – ${day(widget.to)}'}'
                ' · ${list.length >= 300 ? 'the newest 300' : list.length}', style: const TextStyle(fontWeight: FontWeight.w600))),
              if (list.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Nothing here in this period.')),
            ])),
    );
  }
}
