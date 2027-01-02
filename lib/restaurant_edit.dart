import 'package:latlong2/latlong.dart';

import 'current_location.dart';
import 'food_order_page.dart' show FoodPicture;
import 'food_server.dart';
import 'i18n/material.dart';
import 'map_picker.dart';
import 'photo_capture.dart';
import 'supabase/dispatch_server.dart';

/// Takes or chooses a picture and uploads it. Null = stopped or failed.
Future<String?> _photo(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final local = await SpectrumPhotos.choose(context, prefix: 'food', width: 900);
  if (local == null) return null;
  try {
    return await FoodServer.upload(local);
  } catch (_) {
    messenger.showSnackBar(const SnackBar(content: Text('The photo could not be saved. Please try again.')));
    return null;
  }
}

Widget _box(TextEditingController c, String label, {TextInputType? type, int lines = 1, int? max}) => Padding(padding: const EdgeInsets.only(bottom: 12),
  child: TextField(controller: c, keyboardType: type, minLines: 1, maxLines: lines, maxLength: max, decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), counterText: '')));

/// The restaurant itself: the owner changes everything alone. [team]: opened by Dispatch.
class RestaurantEditPage extends StatefulWidget {
  const RestaurantEditPage({super.key, this.restaurant, this.team = false});
  final Map<String, dynamic>? restaurant;
  final bool team;
  @override
  State<RestaurantEditPage> createState() => _RestaurantEditPageState();
}

class _RestaurantEditPageState extends State<RestaurantEditPage> {
  late final r = widget.restaurant ?? const <String, dynamic>{};
  /// What the owner has asked for and SmileYobu is still checking.
  late final Map wait = !widget.team && r['pending'] is Map ? r['pending'] as Map : const {};
  late final name = TextEditingController(text: '${wait['name'] ?? r['name'] ?? ''}'), area = TextEditingController(text: '${r['area'] ?? ''}'),
      phone = TextEditingController(text: '${r['phone'] ?? ''}'), landmarks = TextEditingController(text: '${r['landmarks'] ?? ''}'),
      about = TextEditingController(text: '${r['about'] ?? ''}');
  late int minutes = (r['minutes'] as num?)?.toInt() ?? 30;
  late String opens = '${r['opens'] ?? '13:00'}', closes = '${r['closes'] ?? '22:00'}';
  late bool active = r['active'] != false;
  late LatLng? point = FoodServer.pointOf({...r, if (wait['lat'] != null) ...{'lat': wait['lat'], 'lng': wait['lng']}});
  late List<Map<String, dynamic>> staff = FoodServer.list(r['staff']);
  String? photo, error;
  bool busy = false;

  Future<void> _time(bool first) async {
    final p = (first ? opens : closes).split(':');
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1])));
    if (t == null || !mounted) return;
    final s = '${'${t.hour}'.padLeft(2, '0')}:${'${t.minute}'.padLeft(2, '0')}';
    setState(() => first ? opens = s : closes = s);
  }

  Future<void> _here() async {
    setState(() { busy = true; error = null; });
    try {
      final p = await CurrentLocation.get();
      if (mounted) setState(() => point = p);
    } catch (e) {
      if (mounted) setState(() => error = e is StateError ? e.message : 'Your position was not found. Please try again.');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> _save() async {
    if (name.text.trim().isEmpty) return setState(() => error = 'The name is missing');
    setState(() { busy = true; error = null; });
    try {
      await FoodServer.call('restaurant_save', {'p': {'id': r['id'], 'name': name.text, 'area': area.text, 'phone': phone.text, 'landmarks': landmarks.text, 'about': about.text,
        'lat': point?.latitude, 'lng': point?.longitude, 'photo': photo, 'opens': opens, 'closes': closes, 'minutes': minutes, 'active': active}});
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() { busy = false; error = DispatchServer.friendly(e); });
    }
  }

  Future<void> _helper({String? remove}) async {
    var who = remove;
    if (who == null) {
      final box = TextEditingController();
      who = await showDialog<String>(context: context, builder: (d) => AlertDialog(
        title: const Text('Who helps you?'),
        content: TextField(controller: box, autofocus: true, decoration: const InputDecoration(labelText: 'Email or phone number of the account', border: OutlineInputBorder())),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, box.text.trim()), child: const Text('Add'))]));
    }
    if (who == null || who.isEmpty || !mounted) return;
    setState(() { busy = true; error = null; });
    try {
      await FoodServer.call('restaurant_helper', {'p_restaurant': r['id'], 'p_who': who, 'p_add': remove == null});
      await FoodServer.load();
      for (final x in FoodServer.mine) { if (x['id'] == r['id']) staff = FoodServer.list(x['staff']); }
    } catch (e) {
      if (mounted) error = DispatchServer.friendly(e);
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(r.isEmpty ? 'New restaurant' : widget.team ? '${r['name']}' : 'My restaurant')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      FoodPicture(path: photo ?? r['photo'], size: 170, wide: true),
      const SizedBox(height: 8),
      OutlinedButton.icon(style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)), onPressed: busy ? null : () async {
        final p = await _photo(context);
        if (p != null && mounted) setState(() => photo = p);
      }, icon: const Icon(Icons.add_a_photo_outlined), label: const Text('Change the photo')),
      const SizedBox(height: 16),
      _box(name, 'Name of the restaurant', max: 60), _box(area, 'Area, for example Lamin', max: 60), _box(phone, 'Phone of the restaurant', type: TextInputType.phone),
      _box(about, 'About your food (optional)', lines: 4, max: 400),
      const Text('Place on the map', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
      Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Row(children: [
        Icon(point == null ? Icons.location_off_outlined : Icons.check_circle, color: point == null ? const Color(0xFFB42318) : const Color(0xFF187344)), const SizedBox(width: 8),
        Expanded(child: Text(point == null ? 'Not set yet. Customers cannot see the restaurant.' : 'The place is set.', style: const TextStyle(fontWeight: FontWeight.w600)))])),
      FilledButton.icon(style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)), onPressed: busy ? null : _here,
        icon: const Icon(Icons.my_location), label: const Text('I am at the restaurant now')),
      const SizedBox(height: 8),
      OutlinedButton.icon(style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)), onPressed: busy ? null : () async {
        final p = await Navigator.push<LatLng>(context, MaterialPageRoute(builder: (_) => MapPicker(initial: point, place: '${name.text} ${area.text}', auto: false)));
        if (p != null && mounted) setState(() => point = p);
      }, icon: const Icon(Icons.map_outlined), label: const Text('Show it on the map')),
      if (!widget.team) const Padding(padding: EdgeInsets.only(top: 6), child: Text('SmileYobu checks a new name or place first. Everything else counts at once.')),
      const SizedBox(height: 12), _box(landmarks, 'How the rider finds it (optional)', max: 200),
      const Text('Every day', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
      Card(child: Column(children: [
        ListTile(title: const Text('Opens at'), trailing: Text(opens, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)), onTap: () => _time(true)),
        ListTile(title: const Text('Closes at'), trailing: Text(closes, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)), onTap: () => _time(false)),
        ListTile(title: const Text('Usual cooking time'), subtitle: Text('$minutes min', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton.outlined(tooltip: 'Less', onPressed: minutes <= 5 ? null : () => setState(() => minutes = (minutes - 5).clamp(5, 180)), icon: const Icon(Icons.remove)),
            IconButton.filled(tooltip: 'More', onPressed: minutes >= 180 ? null : () => setState(() => minutes = (minutes + 5).clamp(5, 180)), icon: const Icon(Icons.add))])),
      ])),
      if (!widget.team && r.isNotEmpty) ...[
        const SizedBox(height: 14),
        const Text('Helpers', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
        const Text('They answer orders. They cannot change prices.'),
        for (final s in staff) ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.person_outline), title: Text('${s['name'] ?? ''}'),
          subtitle: Text(s['owner'] == true ? 'Owner' : 'Helper'),
          trailing: s['owner'] == true ? null : IconButton(tooltip: 'Remove', icon: const Icon(Icons.close), onPressed: busy ? null : () => _helper(remove: '${s['user_id']}'))),
        OutlinedButton.icon(onPressed: busy ? null : _helper, icon: const Icon(Icons.person_add_alt), label: const Text('Add a helper')),
      ],
      if (widget.team) SwitchListTile(contentPadding: EdgeInsets.zero, value: active, onChanged: (v) => setState(() => active = v), title: const Text('Show this restaurant')),
      const SizedBox(height: 80),
    ]),
    bottomNavigationBar: _SaveBar(error: error, busy: busy, onSave: _save));
}

class _SaveBar extends StatelessWidget {
  const _SaveBar({required this.error, required this.busy, required this.onSave});
  final String? error;
  final bool busy;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) => SafeArea(child: Padding(padding: EdgeInsets.fromLTRB(16, 6, 16, 12 + MediaQuery.viewInsetsOf(context).bottom),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (error != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(error!, style: const TextStyle(color: Color(0xFFB42318), fontWeight: FontWeight.bold))),
      FilledButton(style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54), textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        onPressed: busy ? null : onSave, child: Text(busy ? 'Please wait…' : 'Save')),
    ])));
}

/// A dish: picture, name, price, group, details and extras.
class DishEditPage extends StatefulWidget {
  const DishEditPage({super.key, required this.restaurant, required this.menu, this.item});
  final String restaurant;
  final List<Map<String, dynamic>> menu;
  final Map<String, dynamic>? item;
  @override
  State<DishEditPage> createState() => _DishEditPageState();
}

class _DishEditPageState extends State<DishEditPage> {
  late final i = widget.item;
  late final name = TextEditingController(text: '${i?['name'] ?? ''}'), price = TextEditingController(text: '${i?['price'] ?? ''}'),
      about = TextEditingController(text: '${i?['about'] ?? ''}'), group = TextEditingController(text: '${i?['category'] ?? ''}');
  late final List<({String name, num price})> extras = [...FoodServer.extras(i ?? const {})];
  late final groups = {for (final x in widget.menu) '${x['category']}', 'Main dishes', 'Drinks'};
  /// At most 3, the first one is shown in the menu.
  late final List<String> photos = FoodServer.photos(i ?? const {});
  bool get sample => photos.isNotEmpty && i?['photo_sample'] == true && photos.first == i?['photo'];
  String? error;
  bool busy = false;

  void _move(int from, int to) => setState(() => photos.insert(to, photos.removeAt(from)));

  bool _has(String n) => extras.any((e) => e.name.toLowerCase() == n.toLowerCase());

  /// Extras of other dishes: one tap instead of typing.
  List<({String name, num price})> get known {
    final out = <String, ({String name, num price})>{};
    for (final x in widget.menu) { for (final e in FoodServer.extras(x)) { if (!_has(e.name)) out.putIfAbsent(e.name.toLowerCase(), () => e); } }
    return out.values.toList();
  }

  Future<void> _extra([int? at]) async {
    final n = TextEditingController(text: at == null ? '' : extras[at].name), p = TextEditingController(text: at == null ? '' : '${extras[at].price}');
    final ok = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
      title: const Text('Extra'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: n, autofocus: at == null, maxLength: 40, decoration: const InputDecoration(labelText: 'Name, for example Extra cheese', border: OutlineInputBorder(), counterText: '')),
        const SizedBox(height: 12),
        TextField(controller: p, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Price in D (0 = free)', border: OutlineInputBorder())),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('OK'))]));
    if (ok != true || !mounted) return;
    final title = n.text.trim(), cost = int.tryParse(p.text.trim());
    final twice = extras.indexed.any((e) => e.$1 != at && e.$2.name.toLowerCase() == title.toLowerCase());
    setState(() {
      if (title.isEmpty || cost == null || cost < 0 || cost > 5000) { error = 'An extra needs a name and a price'; return; }
      if (twice) { error = 'This extra is already there'; return; }
      error = null;
      at == null ? extras.add((name: title, price: cost)) : extras[at] = (name: title, price: cost);
    });
  }

  Future<void> _save({bool delete = false}) async {
    if (delete) {
      final yes = await showDialog<bool>(context: context, builder: (d) => AlertDialog(title: const Text('Delete this dish?'),
        content: const Text('If it is only sold out today, switch it off in the menu instead.'),
        actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('No')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete'))]));
      if (yes != true || !mounted) return;
    } else if (name.text.trim().isEmpty || group.text.trim().isEmpty || (int.tryParse(price.text.trim()) ?? 0) < 1) {
      return setState(() => error = 'Name, price and group are needed');
    }
    setState(() { busy = true; error = null; });
    try {
      await FoodServer.call('restaurant_save_item', {'p_restaurant': widget.restaurant, 'p': {'id': i?['id'], 'name': name.text, 'category': group.text, 'about': about.text,
        'price': int.tryParse(price.text.trim()) ?? 0, 'photos': photos, 'deleted': delete, 'extras': [for (final e in extras) {'name': e.name, 'price': e.price}]}});
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() { busy = false; error = DispatchServer.friendly(e); });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(i == null ? 'New dish' : 'Change the dish'), actions: [
      if (i != null) IconButton(tooltip: 'Delete', onPressed: busy ? null : () => _save(delete: true), icon: const Icon(Icons.delete_outline)),
    ]),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      FoodPicture(path: photos.isEmpty ? null : photos.first, size: 200, wide: true, icon: FoodPicture.iconOf('${name.text} ${group.text}')),
      if (sample) const Padding(padding: EdgeInsets.only(top: 4), child: Text('Example picture. Please add your own.')),
      if (photos.length > 1) const Padding(padding: EdgeInsets.only(top: 6), child: Text('Use the arrows to change the order. Number 1 is shown in the menu.')),
      const SizedBox(height: 8),
      Wrap(spacing: 10, runSpacing: 10, children: [
        for (final (n, p) in [...photos].indexed) SizedBox(width: 96, child: Column(children: [Stack(children: [
          FoodPicture(path: p, size: 96),
          PositionedDirectional(bottom: 4, start: 4, child: CircleAvatar(radius: 13, backgroundColor: const Color(0xFFB45309),
            child: Text('${n + 1}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
          PositionedDirectional(top: 0, end: 0, child: IconButton.filled(visualDensity: VisualDensity.compact, iconSize: 18, tooltip: 'Remove',
            onPressed: busy ? null : () => setState(() => photos.removeAt(n)), icon: const Icon(Icons.close))),
        ]),
          if (photos.length > 1) Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            IconButton(tooltip: 'Move forward', onPressed: busy || n == 0 ? null : () => _move(n, n - 1), icon: const Icon(Icons.arrow_back)),
            IconButton(tooltip: 'Move back', onPressed: busy || n == photos.length - 1 ? null : () => _move(n, n + 1), icon: const Icon(Icons.arrow_forward)),
          ]),
        ])),
        if (photos.length < 3 || sample) SizedBox(width: 96, height: 96, child: OutlinedButton(
          style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(4), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          onPressed: busy ? null : () async {
            setState(() => busy = true);
            final p = await _photo(context);
            if (!mounted) return;
            setState(() {
              busy = false;
              if (p == null) return;
              if (sample) photos.removeAt(0); // his own picture replaces the example
              if (photos.length < 3) photos.add(p);
            });
          },
          child: const Column(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.add_a_photo_outlined), SizedBox(height: 4), Text('Photo', textAlign: TextAlign.center)]))),
      ]),
      const Text('Up to 3 photos'),
      const SizedBox(height: 16),
      _box(name, 'Name of the dish', max: 80), _box(price, 'Price in D', type: TextInputType.number), _box(about, 'What is in it? (optional)', lines: 4, max: 400), _box(group, 'Group in the menu', max: 40),
      Wrap(spacing: 6, children: [for (final g in groups) ChoiceChip(label: Text(g), selected: group.text == g, onSelected: (_) => setState(() => group.text = g))]),
      const SizedBox(height: 16),
      const Text('Extras', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
      const Text('What the customer can add, for example cheese or sauce.'),
      for (final (n, e) in extras.indexed) Card(child: ListTile(title: Text(e.name), subtitle: Text(e.price == 0 ? 'Free' : 'D${e.price}'), onTap: () => _extra(n),
        trailing: IconButton(tooltip: 'Remove', onPressed: () => setState(() => extras.removeAt(n)), icon: const Icon(Icons.close)))),
      const SizedBox(height: 6),
      Wrap(spacing: 6, children: [
        for (final e in known) ActionChip(avatar: const Icon(Icons.add, size: 18), label: Text('${e.name} · D${e.price}'), onPressed: () => setState(() => extras.add(e))),
      ]),
      OutlinedButton.icon(onPressed: _extra, icon: const Icon(Icons.add), label: const Text('New extra')),
      const SizedBox(height: 80),
    ]),
    bottomNavigationBar: _SaveBar(error: error, busy: busy, onSave: _save));
}

/// Dispatch: the menu of a restaurant.
class RestaurantMenuPage extends StatefulWidget {
  const RestaurantMenuPage({super.key, required this.restaurant});
  final Map<String, dynamic> restaurant;
  @override
  State<RestaurantMenuPage> createState() => _RestaurantMenuPageState();
}

class _RestaurantMenuPageState extends State<RestaurantMenuPage> {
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
      if (mounted) setState(() { items = m; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _edit([Map<String, dynamic>? i]) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => DishEditPage(restaurant: '${widget.restaurant['id']}', menu: items!, item: i)));
    await _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Menu · ${widget.restaurant['name']}')),
    floatingActionButton: items == null ? null : FloatingActionButton.extended(onPressed: _edit, icon: const Icon(Icons.add), label: const Text('New dish')),
    body: items == null ? Center(child: error == null ? const CircularProgressIndicator() : Text(error!)) : ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 96), children: [
      for (final (n, i) in items!.indexed) ...[
        if (n == 0 || items![n - 1]['category'] != i['category']) Padding(padding: const EdgeInsets.fromLTRB(4, 14, 4, 4), child: Text('${i['category']}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold))),
        Card(child: ListTile(leading: FoodPicture(path: i['photo'], size: 48, icon: FoodPicture.iconOf('${i['name']} ${i['category']}')), title: Text('${i['name']}'),
          subtitle: Text(i['available'] == true ? 'D${i['price']}' : 'D${i['price']} · Sold out'), trailing: const Icon(Icons.edit_outlined), onTap: () => _edit(i))),
      ],
    ]));
}
