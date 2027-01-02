import 'dart:async';

import 'package:url_launcher/url_launcher.dart';

import 'finance_widgets.dart' show gmd;
import 'food_order_page.dart' show FoodPicture;
import 'food_server.dart';
import 'i18n/material.dart';
import 'offer_alert.dart';
import 'phone_box.dart' show PhoneRule;
import 'reason_dialog.dart';
import 'restaurant_edit.dart';
import 'service_hours.dart';
import 'supabase/dispatch_server.dart';

/// The restaurant: new orders come with a sound, like an offer for a rider. Accept or reject.
class RestaurantPage extends StatefulWidget {
  const RestaurantPage({super.key, this.header, this.only, this.active = true});
  final Widget? header;
  /// Dispatch answers for this restaurant.
  final Map<String, dynamic>? only;
  /// False while another tab is in front.
  final bool active;
  @override
  State<RestaurantPage> createState() => _RestaurantPageState();
}

class _RestaurantPageState extends State<RestaurantPage> with WidgetsBindingObserver {
  Map<String, dynamic>? data;
  List<Map<String, dynamic>>? menu;
  String? error, chosen;
  bool busy = false, front = true;
  int tab = 0;
  Timer? timer;

  List<Map<String, dynamic>> get all => widget.only != null ? [widget.only!] : FoodServer.mine;
  Map<String, dynamic> get own => all.firstWhere((r) => '${r['id']}' == id, orElse: () => const {});
  /// The owner and Dispatch change the restaurant; a helper only answers orders.
  bool get mayChange => widget.only != null || own['owner'] == true;
  String? get id => chosen ?? (all.isEmpty ? null : '${all.first['id']}');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    timer = Timer.periodic(const Duration(seconds: 8), (_) { if (front) _load(); });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    front = state == AppLifecycleState.resumed;
    if (front) _load();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool _waits(Map<String, dynamic> o) => o['state'] == 'waiting' && o['status'] == 'submitted';

  Future<void> _load() async {
    final now = id;
    if (now == null) return;
    try {
      final r = await FoodServer.call('restaurant_orders', {'p_restaurant': now});
      if (!mounted || now != id) return;
      setState(() { data = r; error = null; });
      // Again and again until somebody answers.
      if (front && FoodServer.list(r['orders']).any(_waits)) unawaited(OfferAlert.play());
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _loadMenu() async {
    final now = id;
    if (now == null) return;
    try {
      final m = await FoodServer.menu(now);
      if (mounted) setState(() => menu = m);
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _change(Widget page) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    await FoodServer.load();
    if (!mounted) return;
    setState(() {});
    await _load();
    if (tab == 1) await _loadMenu();
  }

  Future<void> _do(String name, Map<String, dynamic> params) async {
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final r = await FoodServer.call(name, params);
      if (r['message'] != null) messenger.showSnackBar(SnackBar(content: Text('${r['message']}')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
    await _load();
    if (mounted) setState(() => busy = false);
  }

  Future<void> _accept(Map<String, dynamic> o) async {
    final usual = (data?['minutes'] as num?)?.toInt() ?? 30;
    final minutes = await showModalBottomSheet<int>(context: context, showDragHandle: true, builder: (sheet) => SafeArea(
      child: Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('When is the food ready?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 14),
        Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
          for (final m in ({10, 15, 20, 30, 45, 60, usual}.toList()..sort())) SizedBox(width: 104, height: 60, child: m == usual
            ? FilledButton(onPressed: () => Navigator.pop(sheet, m), child: Text('$m min', style: const TextStyle(fontSize: 18)))
            : OutlinedButton(onPressed: () => Navigator.pop(sheet, m), child: Text('$m min', style: const TextStyle(fontSize: 18)))),
        ]),
      ]))));
    if (minutes != null && mounted) await _do('restaurant_accept', {'p_delivery': o['delivery_id'], 'p_minutes': minutes});
  }

  Future<void> _reject(Map<String, dynamic> o) async {
    final reason = await showDialog<String>(context: context, builder: (_) => const ReasonDialog(title: 'Why not?',
      options: ['Something is sold out', 'Too many orders now', 'We are closing'], confirm: 'Reject', back: 'Go back'));
    if (reason != null && mounted) await _do('restaurant_reject', {'p_delivery': o['delivery_id'], 'p_reason': reason});
  }

  ({String text, Color back, Color front}) _state(Map<String, dynamic> o) {
    const blue = (back: Color(0xFFDCEBFF), front: Color(0xFF1656A0)), green = (back: Color(0xFFD9F3E3), front: Color(0xFF187344)),
        red = (back: Color(0xFFFFE1E1), front: Color(0xFFB42318)), amber = (back: Color(0xFFFFF1B8), front: Color(0xFF3D2E00));
    ({String text, Color back, Color front}) make(String t, ({Color back, Color front}) c) => (text: t, back: c.back, front: c.front);
    if (o['state'] == 'rejected') return make('Rejected', red);
    if (o['status'] == 'cancelled') return make('Cancelled', red);
    if (o['status'] == 'delivered') return make('Delivered', green);
    if (const ['collected', 'on_the_way', 'not_available'].contains(o['status'])) return make('With the rider', blue);
    if (o['state'] == 'ready') return make('Ready', green);
    if (o['state'] == 'cooking') return make('Cooking', amber);
    return make('New', amber);
  }

  Widget _order(Map<String, dynamic> o) {
    final waits = _waits(o), s = _state(o);
    final rider = o['rider'] is Map ? o['rider'] as Map : null;
    final open = o['state'] == 'cooking' && const ['submitted', 'assigned', 'heading_to_pickup'].contains(o['status']);
    final ready = DateTime.tryParse('${o['ready_by']}')?.toLocal();
    final waited = (o['seconds_waiting'] as num?)?.toInt() ?? 0;
    String two(int n) => '$n'.padLeft(2, '0');
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(width: waits ? 3 : 1, color: waits ? const Color(0xFFF59E0B) : Theme.of(context).dividerColor)),
      child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text('${o['reference']} · ${o['customer']}', style: const TextStyle(fontWeight: FontWeight.w600))),
          Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4), decoration: BoxDecoration(color: s.back, borderRadius: BorderRadius.circular(20)),
            child: Text(s.text, style: TextStyle(color: s.front, fontWeight: FontWeight.bold))),
        ]),
        const SizedBox(height: 8),
        for (final i in FoodServer.list(o['items'])) ...[
          Text('${i['n']} × ${i['name']}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
          if (FoodServer.added(i).isNotEmpty) Padding(padding: const EdgeInsetsDirectional.only(start: 30, bottom: 4), child: Text(FoodServer.added(i), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
        ],
        const SizedBox(height: 6),
        Text('Food ${gmd((o['food_gmd'] as num?) ?? 0)} · paid'),
        if (waits) Text('Please answer within ${(10 - waited ~/ 60).clamp(1, 10)} minutes.', style: const TextStyle(fontWeight: FontWeight.bold)),
        if (open && ready != null) Text('Ready at about ${two(ready.hour)}:${two(ready.minute)}', style: const TextStyle(fontWeight: FontWeight.bold)),
        if (rider != null && o['status'] != 'delivered') Row(children: [const Icon(Icons.two_wheeler), const SizedBox(width: 8),
          Expanded(child: Text(rider['at_restaurant'] == true ? '${rider['name']} is here' : '${rider['name']} is coming')),
          if ('${rider['phone'] ?? ''}'.isNotEmpty) IconButton(tooltip: 'Call', onPressed: () => launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial('${rider['phone']}'))), icon: const Icon(Icons.call))])
        else if (open && o['search_state'] != 'cooking') const Text('We are looking for a rider.'),
        if (waits) Padding(padding: const EdgeInsets.only(top: 12), child: Row(children: [
          Expanded(child: SizedBox(height: 56, child: OutlinedButton(onPressed: busy ? null : () => _reject(o), child: const Text('Reject', style: TextStyle(fontSize: 18))))),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: SizedBox(height: 56, child: FilledButton(onPressed: busy ? null : () => _accept(o), child: const Text('Accept', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold))))),
        ])),
        if (open) Padding(padding: const EdgeInsets.only(top: 12), child: FilledButton.icon(onPressed: busy ? null : () => _do('restaurant_ready', {'p_delivery': o['delivery_id']}),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)), icon: const Icon(Icons.check), label: const Text('The food is ready', style: TextStyle(fontSize: 17)))),
      ])));
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    final orders = FoodServer.list(d?['orders']);
    final now = orders.where((o) => _waits(o) || o['state'] == 'cooking' || (o['state'] == 'ready' && const ['submitted', 'assigned', 'heading_to_pickup'].contains(o['status'])))
        .where((o) => o['status'] != 'cancelled' && o['status'] != 'delivered').toList()
      ..sort((a, b) => (_waits(b) ? 1 : 0) - (_waits(a) ? 1 : 0));
    final past = orders.where((o) => !now.contains(o)).toList();
    final today = d?['today'] is Map ? d!['today'] as Map : const {};
    return RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(14), physics: const AlwaysScrollableScrollPhysics(), children: [
      if (widget.header != null) ...[widget.header!, const SizedBox(height: 10)],
      if (all.length > 1) Wrap(spacing: 8, children: [for (final r in all) ChoiceChip(label: Text('${r['name']}'), selected: '${r['id']}' == id,
        onSelected: (_) { setState(() { chosen = '${r['id']}'; data = null; menu = null; }); _load(); if (tab == 1) _loadMenu(); })])
      else if (all.length == 1) Text('${all.first['name']}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
      const ClosedNotice(rider: true),
      if (widget.only == null && mayChange && own['pending'] != null) const Card(color: Color(0xFFDCEBFF), child: ListTile(leading: Icon(Icons.hourglass_top, color: Color(0xFF1656A0)),
        title: Text('SmileYobu is checking your new name or place. We will tell you.', style: TextStyle(color: Color(0xFF12304F), fontWeight: FontWeight.w600)))),
      if (widget.only == null && mayChange && own['lat'] == null && own['pending']?['lat'] == null) Card(color: const Color(0xFFFFF1B8), child: ListTile(leading: const Icon(Icons.place_outlined, color: Color(0xFF806000)),
        title: const Text('Customers cannot see you yet. Please set your place on the map.', style: TextStyle(color: Color(0xFF3D2E00), fontWeight: FontWeight.w600)),
        onTap: () => _change(RestaurantEditPage(restaurant: own)))),
      if (widget.only == null && mayChange) Card(child: ListTile(leading: FoodPicture(path: own['photo'], size: 44),
        title: const Text('My restaurant', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)), subtitle: const Text('Photo, phone, hours, place, helpers'),
        trailing: const Icon(Icons.edit_outlined), onTap: () => _change(RestaurantEditPage(restaurant: own)))),
      if (error != null) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(error!, style: const TextStyle(color: Color(0xFFB42318), fontWeight: FontWeight.bold))),
      if (d != null) Card(child: SwitchListTile(value: d['paused'] != true, onChanged: busy ? null : (v) => _do('restaurant_switch', {'p_restaurant': id, 'p_item': null, 'p_on': v}),
        title: Text(d['paused'] == true ? 'No new orders' : d['open_now'] == true ? 'Taking orders' : 'Closed now', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        subtitle: Text('Every day ${d['opens']} – ${d['closes']}'))),
      const SizedBox(height: 8),
      SegmentedButton<int>(showSelectedIcon: false, selected: {tab}, onSelectionChanged: (v) { setState(() => tab = v.first); if (tab == 1) _loadMenu(); }, segments: const [
        ButtonSegment(value: 0, icon: Icon(Icons.receipt_long_outlined), label: Text('Orders')),
        ButtonSegment(value: 1, icon: Icon(Icons.menu_book_outlined), label: Text('Menu')),
        ButtonSegment(value: 2, icon: Icon(Icons.payments_outlined), label: Text('Money')),
      ]),
      const SizedBox(height: 10),
      if (d == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
      if (tab == 0 && d != null) ...[
        for (final o in now) _order(o),
        if (now.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('No orders right now. A new order comes with a sound.', textAlign: TextAlign.center, style: TextStyle(fontSize: 17))),
        if (past.isNotEmpty) const Padding(padding: EdgeInsets.fromLTRB(4, 18, 4, 6), child: Text('Earlier', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold))),
        for (final o in past) _order(o),
      ],
      if (tab == 1) ...[
        if (mayChange) FilledButton.icon(style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: menu == null ? null : () => _change(DishEditPage(restaurant: '$id', menu: menu!)), icon: const Icon(Icons.add), label: const Text('New dish', style: TextStyle(fontSize: 17))),
        Padding(padding: const EdgeInsets.all(6), child: Text(mayChange ? 'Tap a dish to change it. Switch off what is sold out.' : 'Switch off what is sold out.')),
        for (final (n, i) in (menu ?? const <Map<String, dynamic>>[]).indexed) ...[
          if (n == 0 || menu![n - 1]['category'] != i['category']) Padding(padding: const EdgeInsets.fromLTRB(4, 14, 4, 4), child: Text('${i['category']}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold))),
          Card(clipBehavior: Clip.antiAlias, child: ListTile(
            leading: FoodPicture(path: i['photo'], size: 48, icon: FoodPicture.iconOf('${i['name']} ${i['category']}')),
            title: Text('${i['name']}'), subtitle: Text(i['available'] == true ? gmd(i['price'] as num) : 'Sold out'),
            onTap: mayChange ? () => _change(DishEditPage(restaurant: '$id', menu: menu!, item: i)) : null,
            trailing: Switch(value: i['available'] == true,
              onChanged: busy ? null : (v) async { await _do('restaurant_switch', {'p_restaurant': id, 'p_item': i['id'], 'p_on': v}); await _loadMenu(); }))),
        ],
      ],
      if (tab == 2 && d != null) ...[
        for (final (title, value) in [('Orders today', '${today['orders'] ?? 0}'), ('Food today', gmd((today['food'] as num?) ?? 0)),
            ('For the restaurant today', gmd((today['yours'] as num?) ?? 0)), ('SmileYobu still has to pay', gmd((d['owed'] as num?) ?? 0))])
          Card(child: ListTile(title: Text(title), trailing: Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)))),
      ],
    ]));
  }
}
