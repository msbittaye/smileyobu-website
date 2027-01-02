import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'supabase/delivery_server.dart';

/// Ordering food (SQL 079). Hidden until the server says [show].
class FoodServer {
  static SupabaseClient get _db => Supabase.instance.client;

  /// Answer of food_home: show, prices, restaurants, mine (restaurants this person works for).
  static final ValueNotifier<Map<String, dynamic>> home = ValueNotifier(const {});
  static bool get show => home.value['show'] == true;

  static List<Map<String, dynamic>> list(Object? v) =>
      v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
  static List<Map<String, dynamic>> get restaurants => list(home.value['restaurants']);
  static List<Map<String, dynamic>> get mine => list(home.value['mine']);

  static Future<void> load() async {
    if (!DeliveryServer.signedIn) {
      home.value = const {};
      return;
    }
    try {
      final r = await _db.rpc('food_home').timeout(const Duration(seconds: 12));
      if (r is Map) home.value = Map<String, dynamic>.from(r);
    } catch (e) {
      debugPrint('Food is not available: $e'); // the rest of the app works without it
    }
  }

  static num _p(String key, num fallback) => (home.value['prices'] as Map?)?[key] as num? ?? fallback;

  /// Delivery price: the same rule as spectrum_food_price on the server, which has the last word.
  static num price(double km) {
    if (km <= _p('near_km', 2)) return _p('near_gmd', 80);
    if (km <= _p('mid_km', 4)) return _p('mid_gmd', 100);
    return _p('mid_gmd', 100) + (km - _p('mid_km', 4)).ceil() * _p('extra_km_gmd', 20);
  }

  static bool tooFar(double km) => km > _p('max_km', 15);

  static LatLng? pointOf(Map<String, dynamic> r) =>
      r['lat'] is num && r['lng'] is num ? LatLng((r['lat'] as num).toDouble(), (r['lng'] as num).toDouble()) : null;

  /// Road distance without asking Google, good enough for the list.
  static double about(LatLng a, LatLng b) => const Distance().as(LengthUnit.Meter, a, b) / 1000 * 1.3;

  static Future<List<Map<String, dynamic>>> menu(String restaurant) async =>
      list(await _db.rpc('food_menu', params: {'p_restaurant': restaurant}).timeout(const Duration(seconds: 15)));

  static Future<Map<String, dynamic>> call(String name, [Map<String, dynamic> params = const {}]) async {
    final r = await _db.rpc(name, params: params).timeout(const Duration(seconds: 20));
    return r is Map ? Map<String, dynamic>.from(r) : {'value': r};
  }

  static Future<({String name, String phone})> me() async {
    final row = await _db.from('profiles').select('full_name, phone').eq('id', DeliveryServer.currentUserId ?? '').maybeSingle();
    return (name: '${row?['full_name'] ?? ''}'.trim(), phone: '${row?['phone'] ?? ''}'.trim());
  }

  /// Extras of a dish: name and price.
  static List<({String name, num price})> extras(Map<String, dynamic> item) =>
      [for (final e in list(item['extras'])) (name: '${e['name']}', price: (e['price'] as num?) ?? 0)];

  /// "2 × Burger", and under it what was added.
  static String added(Map<String, dynamic> i) => i['extras'] is List && (i['extras'] as List).isNotEmpty ? '+ ${(i['extras'] as List).join(', ')}' : '';

  /// Example pictures are in the app itself ("asset:…"), own pictures are on the server.
  static String? asset(Object? path) => '${path ?? ''}'.startsWith('asset:') ? 'assets/food/${'$path'.substring(6)}.jpg' : null;

  /// All pictures of a dish, the main one first.
  static List<String> photos(Map<String, dynamic> item) => [
    if ('${item['photo'] ?? ''}'.isNotEmpty) '${item['photo']}',
    if (item['more_photos'] is List) for (final p in item['more_photos'] as List) '$p',
  ];

  /// Free pictures whose photographer must be named.
  static String? credit(Object? path) => path == 'asset:malta' ? 'Photo: Banku, CC BY-SA 3.0, cropped' : null;

  static String? photo(Object? path) => '${path ?? ''}'.isEmpty ? null : _db.storage.from('food-photos').getPublicUrl('$path');

  /// Restaurant or Dispatch: picture of a restaurant or a dish.
  static Future<String> upload(String local) async {
    final path = '${DateTime.now().microsecondsSinceEpoch}.jpg';
    await _db.storage.from('food-photos').upload(path, File(local), fileOptions: const FileOptions(contentType: 'image/jpeg'));
    return path;
  }
}

/// One line of an order: a dish with its extras.
class FoodLine {
  FoodLine(this.item, this.extras, this.n);
  Map<String, dynamic> item;
  final Set<String> extras;
  int n;

  String get id => '${item['id']}';
  num get unit => (item['price'] as num) + FoodServer.extras(item).where((e) => extras.contains(e.name)).fold<num>(0, (s, e) => s + e.price);
}

/// What was chosen at each restaurant, until the order is paid or the app is closed.
class FoodBasket {
  static final Map<String, FoodBasket> _all = {};
  static String? _user;
  final List<FoodLine> lines = [];

  static FoodBasket of(Object? restaurant) {
    if (_user != DeliveryServer.currentUserId) { _all.clear(); _user = DeliveryServer.currentUserId; } // another account on this phone
    return _all.putIfAbsent('$restaurant', FoodBasket.new);
  }

  num get total => lines.fold<num>(0, (s, l) => s + l.n * l.unit);
  int count(Object? item) => lines.where((l) => l.id == '$item').fold(0, (s, l) => s + l.n);

  void add(Map<String, dynamic> item, Set<String> extras, int n) {
    for (final l in lines) {
      if (l.id == '${item['id']}' && l.extras.length == extras.length && l.extras.containsAll(extras)) {
        l.n = (l.n + n).clamp(1, 50);
        return;
      }
    }
    lines.add(FoodLine(item, {...extras}, n));
  }

  void less(Object? item) {
    final i = lines.lastIndexWhere((l) => l.id == '$item');
    if (i >= 0 && --lines[i].n < 1) lines.removeAt(i);
  }

  /// The menu was read again: new prices, and nothing that is sold out.
  void refresh(List<Map<String, dynamic>> menu) {
    final now = {for (final i in menu) if (i['available'] == true) '${i['id']}': i};
    lines.removeWhere((l) {
      final i = now[l.id];
      if (i == null) return true;
      l.item = i;
      final names = {for (final e in FoodServer.extras(i)) e.name};
      l.extras.removeWhere((x) => !names.contains(x));
      return false;
    });
  }
}
