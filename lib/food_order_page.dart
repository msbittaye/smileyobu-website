import 'package:latlong2/latlong.dart';

import 'current_location.dart';
import 'finance_widgets.dart' show gmd;
import 'food_server.dart';
import 'google_maps_service.dart';
import 'i18n/material.dart';
import 'online_delivery_sync.dart';
import 'pay_online_card.dart' show OnlinePay;
import 'reverse_geocoding_service.dart';
import 'saved_places.dart';
import 'service_hours.dart';
import 'settlement_service.dart';
import 'supabase/delivery_server.dart';
import 'supabase/dispatch_server.dart';

/// Where the food goes: Home, another saved place, or here.
class FoodPlace {
  const FoodPlace({required this.label, required this.point, this.name = '', this.landmarks = ''});
  final String label, name, landmarks;
  final LatLng point;

  factory FoodPlace.saved(SavedPlace p) => FoodPlace(label: p.label, point: p.point, name: p.placeName, landmarks: p.landmarks);

  /// The last choice of this account, until the app is closed.
  static FoodPlace? _chosen;
  static String? _of;

  IconData get icon => label == 'Where I am now' ? Icons.my_location : savedPlaceIcon(label);
  static FoodPlace? get chosen => _of == DeliveryServer.currentUserId ? _chosen : null;
  static set chosen(FoodPlace? p) { _chosen = p; _of = DeliveryServer.currentUserId; }
}

/// A picture, or a plate when there is none yet.
class FoodPicture extends StatelessWidget {
  const FoodPicture({super.key, required this.path, this.size = 64, this.wide = false, this.icon = Icons.restaurant});
  final Object? path;
  final double size;
  /// As wide as the page, [size] high.
  final bool wide;
  final IconData icon;

  static IconData iconOf(Object? category) {
    final c = '$category'.toLowerCase();
    if (c.contains('water')) return Icons.water_drop_outlined;
    if (c.contains('drink') || c.contains('juice') || c.contains('malta')) return Icons.local_drink_outlined;
    if (c.contains('dessert')) return Icons.icecream_outlined;
    if (c.contains('rice')) return Icons.rice_bowl_outlined;
    if (c.contains('breakfast')) return Icons.free_breakfast_outlined;
    if (c.contains('lunch')) return Icons.dinner_dining_outlined;
    if (c.contains('main')) return Icons.lunch_dining_outlined;
    return Icons.restaurant;
  }

  @override
  Widget build(BuildContext context) {
    final asset = FoodServer.asset(path), url = asset == null ? FoodServer.photo(path) : null;
    final w = wide ? double.infinity : size;
    final empty = Container(width: w, height: size, alignment: Alignment.center, color: const Color(0xFFFFE8C2),
      child: Icon(icon, size: size * (wide ? 0.35 : 0.55), color: const Color(0xFF7A4A00)));
    return ClipRRect(borderRadius: BorderRadius.circular(12), child: asset != null ? Image.asset(asset, width: w, height: size, fit: BoxFit.cover, errorBuilder: (_, __, ___) => empty)
      : url == null ? empty
      : Image.network(url, width: w, height: size, fit: BoxFit.cover, cacheWidth: wide ? 1080 : (size * 3).round(), errorBuilder: (_, __, ___) => empty));
  }
}

/// Step 1: the restaurants, the nearest first, with the delivery price.
class FoodPage extends StatefulWidget {
  const FoodPage({super.key});
  @override
  State<FoodPage> createState() => _FoodPageState();
}

class _FoodPageState extends State<FoodPage> {
  List<SavedPlace> places = const [];
  bool loading = true, locating = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final saved = await SavedPlacesStore.load();
    await FoodServer.load();
    if (!mounted) return;
    setState(() {
      places = saved;
      if (FoodPlace.chosen == null) {
        for (final p in saved) { if (p.label == 'Home') FoodPlace.chosen = FoodPlace.saved(p); }
      }
      loading = false;
    });
  }

  Future<void> _choose() async {
    final choice = await showModalBottomSheet<Object>(context: context, showDragHandle: true, isScrollControlled: true,
      builder: (sheet) => SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Where do we bring the food?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        for (final p in places) ListTile(minVerticalPadding: 14, leading: Icon(savedPlaceIcon(p.label), size: 30, color: const Color(0xFFB45309)),
          title: Text(p.label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          subtitle: p.placeName.isEmpty ? null : Text(p.placeName, maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: () => Navigator.pop(sheet, p)),
        ListTile(minVerticalPadding: 14, leading: const Icon(Icons.my_location, size: 30, color: Color(0xFF1656A0)),
          title: const Text('Where I am now', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)), onTap: () => Navigator.pop(sheet, 'here')),
        ListTile(minVerticalPadding: 14, leading: const Icon(Icons.add_home_outlined, size: 30, color: Color(0xFF1656A0)),
          title: Text(places.any((p) => p.label == 'Home') ? 'Add another place' : 'Add my home', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)), onTap: () => Navigator.pop(sheet, 'add')),
      ]))));
    if (choice == null || !mounted) return;
    if (choice is SavedPlace) return setState(() => FoodPlace.chosen = FoodPlace.saved(choice));
    if (choice == 'add') {
      final before = {for (final p in places) p.id};
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SavedPlaceEditor(suggestedLabel: places.any((p) => p.label == 'Home') ? 'Other' : 'Home')));
      final now = await SavedPlacesStore.load();
      if (!mounted) return;
      setState(() {
        places = now;
        for (final p in now) { if (!before.contains(p.id)) FoodPlace.chosen = FoodPlace.saved(p); }
      });
      return;
    }
    setState(() => locating = true);
    try {
      final point = await CurrentLocation.get();
      final name = await ReverseGeocodingService.describe(point).timeout(const Duration(seconds: 8), onTimeout: () => null) ?? '';
      // Google calls most of the Kombos "Serrekunda": the quarter comes first.
      final town = await SettlementService.near(point);
      FoodPlace.chosen = FoodPlace(label: 'Where I am now', point: point,
        name: town == null || name.toLowerCase().contains(town.toLowerCase()) ? name : name.isEmpty ? town : '$town · $name');
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is StateError ? e.message : 'Your position was not found. Please try again.')));
    }
    if (mounted) setState(() => locating = false);
  }

  @override
  Widget build(BuildContext context) {
    final to = FoodPlace.chosen;
    final all = [for (final r in FoodServer.restaurants) (r: r, km: to == null || FoodServer.pointOf(r) == null ? null : FoodServer.about(FoodServer.pointOf(r)!, to.point))]
        .where((x) => x.km == null || !FoodServer.tooFar(x.km!)).toList()
      ..sort((a, b) {
        final open = (b.r['open_now'] == true ? 1 : 0) - (a.r['open_now'] == true ? 1 : 0);
        return open != 0 ? open : (a.km ?? 0).compareTo(b.km ?? 0);
      });
    return Scaffold(
      appBar: AppBar(title: const Text('Order food')),
      body: loading ? const Center(child: CircularProgressIndicator()) : RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(14), children: [
        Card(color: const Color(0xFFFFF1DC), child: ListTile(minVerticalPadding: 14, onTap: locating ? null : _choose,
          leading: Icon(to == null ? Icons.add_location_alt_outlined : to.icon, size: 32, color: const Color(0xFF7A4A00)),
          title: Text(to == null ? 'Where do we bring the food?' : to.label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF2B2100))),
          subtitle: to == null || to.name.isEmpty ? null : Text(to.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFF2B2100))),
          trailing: locating ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.edit_outlined, color: Color(0xFF7A4A00)))),
        const ClosedNotice(rider: true),
        const SizedBox(height: 8),
        for (final x in all) Card(clipBehavior: Clip.antiAlias, child: InkWell(
          onTap: () async {
            if (FoodPlace.chosen == null) await _choose();
            if (!context.mounted || FoodPlace.chosen == null) return;
            await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => FoodMenuPage(restaurant: x.r)));
            if (mounted) setState(() {});
          },
          child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
            FoodPicture(path: x.r['photo'], size: 76),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${x.r['name']}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
              Text('${x.r['area']}'),
              if ('${x.r['about'] ?? ''}'.isNotEmpty) Text('${x.r['about']}', maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 4),
              if (x.r['open_now'] == true) Text('Open · about ${x.r['minutes']} min', style: TextStyle(fontWeight: FontWeight.w600, color: _green(context)))
              else Text(x.r['paused'] == true ? 'Not taking orders now' : 'Closed · ${x.r['opens']} – ${x.r['closes']}', style: const TextStyle(fontWeight: FontWeight.w600)),
              if (x.km case final km?) Text('Delivery about ${gmd(FoodServer.price(km))}${km > 4 ? ' · far away' : ''}'),
            ])),
            const Icon(Icons.chevron_right),
          ])))),
        // Only SmileYobu's team: why a restaurant is not in the list.
        if (FoodServer.home.value['hidden'] case final List h? when h.isNotEmpty) Card(color: const Color(0xFFFFF1B8), child: ListTile(
          leading: const Icon(Icons.place_outlined, color: Color(0xFF806000)),
          title: Text('Not shown, because the place on the map is missing: ${h.join(', ')}', style: const TextStyle(color: Color(0xFF3D2E00), fontWeight: FontWeight.w600)))),
        if (all.isEmpty) const Padding(padding: EdgeInsets.all(28), child: Text('No restaurant near this place yet.', textAlign: TextAlign.center, style: TextStyle(fontSize: 17))),
      ])));
  }
}

Color _green(BuildContext context) => Theme.of(context).brightness == Brightness.dark ? const Color(0xFF6FDC9A) : const Color(0xFF187344);

/// Minus, number, plus. Without a number: only plus.
class _Count extends StatelessWidget {
  const _Count({required this.n, required this.onChange});
  final int n;
  final ValueChanged<int> onChange;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
    if (n > 0) IconButton.outlined(tooltip: 'One less', onPressed: () => onChange(n - 1), icon: const Icon(Icons.remove)),
    if (n > 0) SizedBox(width: 30, child: Text('$n', textAlign: TextAlign.center, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold))),
    IconButton.filled(tooltip: 'One more', onPressed: n >= 50 ? null : () => onChange(n + 1), icon: const Icon(Icons.add)),
  ]);
}

/// Step 2: the menu. Tap a dish to see it big, with its extras.
class FoodMenuPage extends StatefulWidget {
  const FoodMenuPage({super.key, required this.restaurant});
  final Map<String, dynamic> restaurant;
  @override
  State<FoodMenuPage> createState() => _FoodMenuPageState();
}

class _FoodMenuPageState extends State<FoodMenuPage> {
  late final basket = FoodBasket.of(widget.restaurant['id']);
  List<Map<String, dynamic>>? items;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final m = await FoodServer.menu('${widget.restaurant['id']}');
      if (!mounted) return;
      setState(() { items = m; error = null; basket.refresh(m); });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _dish(int index) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => FoodDishPage(restaurant: widget.restaurant, menu: items!, index: index)));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final list = items ?? const <Map<String, dynamic>>[];
    final open = widget.restaurant['open_now'] == true;
    return Scaffold(
      appBar: AppBar(title: Text('${widget.restaurant['name']}')),
      body: items == null && error == null ? const Center(child: CircularProgressIndicator()) : ListView(padding: const EdgeInsets.fromLTRB(14, 4, 14, 24), children: [
        if (error != null) ListTile(title: Text(error!), trailing: TextButton(onPressed: _load, child: const Text('Try again'))),
        if (widget.restaurant['photo'] != null) Padding(padding: const EdgeInsets.only(top: 6), child: FoodPicture(path: widget.restaurant['photo'], size: 150, wide: true)),
        if ('${widget.restaurant['about'] ?? ''}'.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(4, 8, 4, 0), child: Text('${widget.restaurant['about']}', style: const TextStyle(fontSize: 16))),
        if (!open) Card(color: const Color(0xFF1B2A4A), child: ListTile(leading: const Icon(Icons.nightlight_round, color: Color(0xFFF59E0B)),
          title: Text('Closed now. Open every day ${widget.restaurant['opens']} – ${widget.restaurant['closes']}.', style: const TextStyle(color: Colors.white)))),
        for (final (n, i) in list.indexed) ...[
          if (n == 0 || list[n - 1]['category'] != i['category']) Padding(padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
            child: Text('${i['category']}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
          Card(clipBehavior: Clip.antiAlias, child: InkWell(onTap: () => _dish(n), child: Padding(padding: const EdgeInsets.all(10), child: Row(children: [
            FoodPicture(path: i['photo'], size: 76, icon: FoodPicture.iconOf('${i['name']} ${i['category']}')),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${i['name']}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              if ('${i['about'] ?? ''}'.isNotEmpty) Text('${i['about']}', maxLines: 2, overflow: TextOverflow.ellipsis),
              Text(i['available'] == true ? gmd(i['price'] as num) : 'Sold out', style: const TextStyle(fontSize: 16)),
            ])),
            if (i['available'] == true && open) _Count(n: basket.count(i['id']), onChange: (v) {
              if (v < basket.count(i['id'])) return setState(() => basket.less(i['id']));
              // With extras to choose: the dish opens.
              if (FoodServer.extras(i).isNotEmpty) { _dish(n); } else { setState(() => basket.add(i, const {}, 1)); }
            }),
          ])))),
        ],
      ]),
      bottomNavigationBar: !open || basket.lines.isEmpty ? null : SafeArea(child: Padding(padding: const EdgeInsets.fromLTRB(14, 6, 14, 12), child: FilledButton(
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56), textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        onPressed: () async {
          final done = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => FoodCheckoutPage(restaurant: widget.restaurant, menu: list)));
          if (done == true) basket.lines.clear();
          if (!context.mounted) return;
          if (done == true) { Navigator.pop(context); } else { setState(() {}); }
        },
        child: Text('Continue · ${gmd(basket.total)}')))));
  }
}

/// A dish: big picture, what it is, extras, how many. Swipe to the next one.
class FoodDishPage extends StatefulWidget {
  const FoodDishPage({super.key, required this.restaurant, required this.menu, required this.index});
  final Map<String, dynamic> restaurant;
  final List<Map<String, dynamic>> menu;
  final int index;
  @override
  State<FoodDishPage> createState() => _FoodDishPageState();
}

class _FoodDishPageState extends State<FoodDishPage> {
  late final pages = PageController(initialPage: widget.index);
  late int at = widget.index;
  final Map<int, Set<String>> extras = {};
  final Map<int, int> many = {};
  /// Which picture of each dish is shown big.
  final Map<int, int> picture = {};

  @override
  void dispose() {
    pages.dispose();
    super.dispose();
  }

  void _go(int to) => pages.animateToPage(to, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);

  void _zoom(String? path) {
    final asset = FoodServer.asset(path), url = asset == null ? FoodServer.photo(path) : null;
    if (asset == null && url == null) return;
    showDialog<void>(context: context, builder: (d) => Dialog(insetPadding: const EdgeInsets.all(8), clipBehavior: Clip.antiAlias, child: Stack(children: [
      InteractiveViewer(maxScale: 5, child: asset != null ? Image.asset(asset, width: double.infinity, fit: BoxFit.contain)
        : Image.network(url!, width: double.infinity, fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox(height: 200, child: Icon(Icons.restaurant, size: 60)))),
      PositionedDirectional(top: 4, end: 4, child: IconButton.filled(tooltip: 'Close', onPressed: () => Navigator.pop(d), icon: const Icon(Icons.close))),
    ])));
  }

  Widget _page(int index) {
    final i = widget.menu[index], chosen = extras.putIfAbsent(index, () => {});
    final can = i['available'] == true && widget.restaurant['open_now'] == true;
    final all = FoodServer.photos(i), shown = all.isEmpty ? null : all[(picture[index] ?? 0).clamp(0, all.length - 1)];
    return ListView(key: PageStorageKey('dish-$index'), padding: const EdgeInsets.fromLTRB(14, 4, 14, 24), children: [
      GestureDetector(onTap: () => _zoom(shown), child: FoodPicture(path: shown, size: 260, wide: true, icon: FoodPicture.iconOf('${i['name']} ${i['category']}'))),
      if (all.length > 1) Padding(padding: const EdgeInsets.only(top: 8), child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        for (final (n, p) in all.indexed) GestureDetector(onTap: () => setState(() => picture[index] = n), child: Container(margin: const EdgeInsets.symmetric(horizontal: 5), padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(width: 3, color: p == shown ? const Color(0xFFB45309) : Colors.transparent)), child: FoodPicture(path: p, size: 64))),
      ])),
      if (i['photo_sample'] == true && shown != null && shown == i['photo']) const Padding(padding: EdgeInsets.only(top: 4), child: Text('Example picture', textAlign: TextAlign.end)),
      if (FoodServer.credit(shown) case final c?) Align(alignment: AlignmentDirectional.centerEnd, child: PlainText(c, style: const TextStyle(fontSize: 12))),
      const SizedBox(height: 10),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Text('${i['name']}', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold))),
        const SizedBox(width: 10),
        Text(gmd(i['price'] as num), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
      ]),
      if ('${i['about'] ?? ''}'.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('${i['about']}', style: const TextStyle(fontSize: 17))),
      if (i['available'] != true) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Sold out', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFFB42318)))),
      if (can && FoodServer.extras(i).isNotEmpty) ...[
        const Padding(padding: EdgeInsets.fromLTRB(4, 18, 4, 4), child: Text('Anything extra?', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold))),
        Card(child: Column(children: [
          for (final e in FoodServer.extras(i)) CheckboxListTile(value: chosen.contains(e.name), controlAffinity: ListTileControlAffinity.leading,
            title: Text(e.name, style: const TextStyle(fontSize: 17)), secondary: Text(e.price == 0 ? 'Free' : '+ ${gmd(e.price)}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            onChanged: (v) => setState(() => v == true ? chosen.add(e.name) : chosen.remove(e.name))),
        ])),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.menu[at], n = many[at] ?? 1;
    final can = i['available'] == true && widget.restaurant['open_now'] == true;
    final unit = FoodLine(i, extras[at] ?? const {}, 1).unit;
    return Scaffold(
      appBar: AppBar(title: Text('${i['category']}'), actions: [
        IconButton(tooltip: 'Dish before', onPressed: at == 0 ? null : () => _go(at - 1), icon: const Icon(Icons.arrow_back_ios_new)),
        IconButton(tooltip: 'Next dish', onPressed: at == widget.menu.length - 1 ? null : () => _go(at + 1), icon: const Icon(Icons.arrow_forward_ios)),
      ]),
      body: PageView.builder(controller: pages, itemCount: widget.menu.length, onPageChanged: (v) => setState(() => at = v), itemBuilder: (_, x) => _page(x)),
      bottomNavigationBar: !can ? null : SafeArea(child: Padding(padding: const EdgeInsets.fromLTRB(14, 6, 14, 12), child: Row(children: [
        _Count(n: n, onChange: (v) => setState(() => many[at] = v < 1 ? 1 : v)),
        const SizedBox(width: 12),
        Expanded(child: FilledButton(style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56), textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          onPressed: () { FoodBasket.of(widget.restaurant['id']).add(i, extras[at] ?? const {}, n); Navigator.pop(context); },
          child: Text('Add · ${gmd(unit * n)}'))),
      ]))));
  }
}

/// Step 3: check, something to drink, and pay.
class FoodCheckoutPage extends StatefulWidget {
  const FoodCheckoutPage({super.key, required this.restaurant, required this.menu});
  final Map<String, dynamic> restaurant;
  final List<Map<String, dynamic>> menu;

  /// Opens the page of the delivery (set by main.dart).
  static Future<void> Function(String deliveryId)? openDelivery;

  @override
  State<FoodCheckoutPage> createState() => _FoodCheckoutPageState();
}

class _FoodCheckoutPageState extends State<FoodCheckoutPage> {
  double? km;
  ({String name, String phone})? me;
  String? error;
  bool busy = false;

  late final basket = FoodBasket.of(widget.restaurant['id']);
  num get food => basket.total;
  /// Offered once more before paying.
  late final drinks = [for (final i in widget.menu) if (i['available'] == true && '${i['category']}'.toLowerCase().contains('drink')) i];

  void _change(VoidCallback f) {
    setState(f);
    if (basket.lines.isEmpty) Navigator.pop(context);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => error = null);
    final from = FoodServer.pointOf(widget.restaurant), to = FoodPlace.chosen!.point;
    if (from == null) return;
    try {
      final who = await FoodServer.me();
      final road = await GoogleMapsService.route([from, to]);
      if (mounted) setState(() { me = who; km = road?.km ?? FoodServer.about(from, to); });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _pay() async {
    final place = FoodPlace.chosen!, who = me!, distance = double.parse(km!.toStringAsFixed(2));
    setState(() { busy = true; error = null; });
    try {
      final r = await FoodServer.call('food_order', {'p': {
        'restaurant_id': widget.restaurant['id'], 'items': [for (final l in basket.lines) {'id': l.id, 'n': l.n, 'extras': [...l.extras]}],
        'lat': place.point.latitude, 'lng': place.point.longitude, 'label': place.name.isEmpty ? place.label : place.name,
        'landmarks': place.landmarks, 'km': distance, 'name': who.name, 'phones': [who.phone],
        'total': food + FoodServer.price(distance)}});
      await OnlineDeliverySync.restore();
      if (!mounted) return;
      await OnlinePay.open(context, '${r['id']}');
      if (!mounted) return;
      Navigator.pop(context, true);
      await FoodCheckoutPage.openDelivery?.call('${r['id']}');
    } catch (e) {
      if (mounted) setState(() { busy = false; error = DispatchServer.friendly(e); });
    }
  }

  @override
  Widget build(BuildContext context) {
    final place = FoodPlace.chosen!;
    final far = km != null && FoodServer.tooFar(km!);
    final missing = me != null && (me!.name.isEmpty || me!.phone.isEmpty);
    final delivery = km == null ? null : FoodServer.price(double.parse(km!.toStringAsFixed(2)));
    Widget line(String left, String right, {bool bold = false}) => Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: Row(children: [
      Expanded(child: Text(left, style: TextStyle(fontSize: bold ? 20 : 17, fontWeight: bold ? FontWeight.bold : null))),
      Text(right, style: TextStyle(fontSize: bold ? 20 : 17, fontWeight: FontWeight.bold)),
    ]));
    return Scaffold(
      appBar: AppBar(title: const Text('Your order')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        Card(child: ListTile(leading: const Icon(Icons.restaurant, size: 30, color: Color(0xFFB45309)),
          title: Text('${widget.restaurant['name']}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)), subtitle: Text('${widget.restaurant['area']}'))),
        Card(child: ListTile(leading: Icon(place.icon, size: 30, color: const Color(0xFFB45309)),
          title: Text(place.label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)), subtitle: place.name.isEmpty ? null : Text(place.name))),
        const SizedBox(height: 6),
        Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(children: [
          for (final l in [...basket.lines]) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('${l.item['name']}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            if (l.extras.isNotEmpty) Text('+ ${l.extras.join(', ')}'),
            Row(children: [
              _Count(n: l.n, onChange: busy ? (_) {} : (v) => _change(() => v < 1 ? basket.lines.remove(l) : l.n = v)),
              const Spacer(), Text(gmd(l.n * l.unit), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            ]),
          ])),
          const Divider(),
          line('Delivery', delivery == null ? '…' : gmd(delivery)),
          if (km != null && km! > 4 && !far) const Align(alignment: AlignmentDirectional.centerStart, child: Text('The restaurant is far away, so the delivery costs more.')),
          const Divider(),
          line('Total', delivery == null ? '…' : gmd(food + delivery), bold: true),
        ]))),
        if (drinks.any((d) => basket.count(d['id']) == 0)) ...[
          const Padding(padding: EdgeInsets.fromLTRB(4, 14, 4, 6), child: Text('Something to drink?', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold))),
          SizedBox(height: 176, child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final d in drinks) if (basket.count(d['id']) == 0) SizedBox(width: 134, child: Card(clipBehavior: Clip.antiAlias, child: InkWell(
              onTap: busy ? null : () => _change(() => basket.add(d, const {}, 1)),
              child: Padding(padding: const EdgeInsets.all(8), child: Column(children: [
                FoodPicture(path: d['photo'], size: 64, icon: FoodPicture.iconOf('${d['name']} drink')),
                const SizedBox(height: 6),
                Expanded(child: Text('${d['name']}', maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center)),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [const Icon(Icons.add_circle, color: Color(0xFFB45309)), const SizedBox(width: 6),
                  Text(gmd(d['price'] as num), style: const TextStyle(fontWeight: FontWeight.bold))]),
              ]))))),
          ])),
        ],
        const SizedBox(height: 6),
        const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(Icons.info_outline), SizedBox(width: 8),
          Expanded(child: Text('You pay now, and the restaurant starts to cook. If it cannot make your order, you get your money back.'))]),
        if (far) const Padding(padding: EdgeInsets.only(top: 12), child: Text('This place is too far from the restaurant.', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFFB42318)))),
        if (missing) const Padding(padding: EdgeInsets.only(top: 12), child: Text('Your name and phone number are needed. Please complete your profile.', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFFB42318)))),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Row(children: [
          Expanded(child: Text(error!, style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFFB42318)))),
          TextButton(onPressed: _load, child: const Text('Try again'))])),
      ]),
      bottomNavigationBar: SafeArea(child: Padding(padding: const EdgeInsets.fromLTRB(14, 6, 14, 12), child: FilledButton.icon(
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(58), textStyle: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
        onPressed: busy || delivery == null || me == null || far || missing ? null : _pay,
        icon: busy ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.lock_outline),
        label: Text(delivery == null ? 'Please wait…' : 'Pay ${gmd(food + delivery)}')))));
  }
}

/// On the page of a delivery: what was ordered and how far the kitchen is. [rider]: what to collect.
class FoodCard extends StatelessWidget {
  const FoodCard({super.key, required this.food, this.rider = false});
  final Map<String, dynamic> food;
  final bool rider;

  static String stateText(Map<String, dynamic> food) => switch ('${food['state']}') {
    'unpaid' => 'Waiting for your payment',
    'waiting' => 'The restaurant is looking at your order',
    'cooking' => 'Your food is being cooked',
    'ready' => 'Your food is ready',
    'rejected' => 'The restaurant cannot make this order',
    _ => '',
  };

  @override
  Widget build(BuildContext context) {
    final ready = DateTime.tryParse('${food['ready_by']}')?.toLocal();
    String two(int n) => '$n'.padLeft(2, '0');
    return Card(color: const Color(0xFFFFF1DC), child: Padding(padding: const EdgeInsets.all(14), child: DefaultTextStyle.merge(
      style: const TextStyle(color: Color(0xFF2B2100), fontSize: 16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [const Icon(Icons.restaurant, color: Color(0xFF7A4A00)), const SizedBox(width: 10),
          Expanded(child: Text('${food['restaurant']}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF2B2100))))]),
        const SizedBox(height: 6),
        if (!rider) Text(stateText(food), style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF2B2100))),
        if (rider) Text(food['state'] == 'ready' ? 'The food is ready. Please collect:' : 'Please collect:', style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF2B2100))),
        if (food['state'] == 'cooking' && ready != null) Text('Ready at about ${two(ready.hour)}:${two(ready.minute)}'),
        const SizedBox(height: 6),
        for (final i in FoodServer.list(food['items'])) ...[
          Text('${i['n']} × ${i['name']}'),
          if (FoodServer.added(i).isNotEmpty) Padding(padding: const EdgeInsetsDirectional.only(start: 26), child: Text(FoodServer.added(i))),
        ],
        if (!rider) Padding(padding: const EdgeInsets.only(top: 6), child: Text('Food ${gmd((food['food_gmd'] as num?) ?? 0)}, plus the delivery')),
      ]))));
  }
}
