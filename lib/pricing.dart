import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'supabase/spectrum_supabase.dart';

/// The normal price: a lowest price that covers the first km, then a price per km, rounded to D5.
/// The numbers are kept on the server (table price_settings), so they can change without a new app version.
class Pricing {
  // Used only until the server has answered once (owner, 26 Dec 2026: D80 for 2 km, then D20 per km).
  static double _base = 80, _includedKm = 2, _extraKm = 20;
  static double get base => _base;
  static double get includedKm => _includedKm;
  static double get extraKm => _extraKm;
  static const toleranceKm = 1.0;  // address corrections within 1 km keep the price
  static const _key = 'smileyobu_prices';

  /// The prices saved on this phone, then the newest ones from the server. Never throws.
  static Future<void> load() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_key);
      if (saved != null) _use(jsonDecode(saved));
    } catch (_) {/* the numbers above */}
    await refresh();
  }

  /// Before a price is shown. Without an answer the last known prices stay; the server checks every price anyway.
  static Future<void> refresh() async {
    try {
      final prices = await SpectrumSupabase.client.rpc('get_prices').timeout(const Duration(seconds: 5));
      if (_use(prices)) await (await SharedPreferences.getInstance()).setString(_key, jsonEncode(prices));
    } catch (_) {/* no connection */}
  }

  static bool _use(Object? json) {
    if (json is! Map) return false;
    final base = json['base_gmd'], included = json['included_km'], extra = json['extra_km_gmd'];
    if (base is! num || included is! num || extra is! num || base <= 0 || included < 0 || extra <= 0) return false;
    _base = base.toDouble();
    _includedKm = included.toDouble();
    _extraKm = extra.toDouble();
    return true;
  }

  static double fare(double km) {
    if (!km.isFinite || km < 0) throw ArgumentError('Invalid distance');
    final raw = _base + (km > _includedKm ? km - _includedKm : 0) * _extraKm;
    return (raw / 5).round() * 5.0;
  }
  static double adjustment(double quotedKm, double actualKm) {
    if (!quotedKm.isFinite || !actualKm.isFinite || quotedKm < 0 || actualKm < 0) throw ArgumentError('Invalid distance');
    if ((actualKm - quotedKm).abs() <= toleranceKm) return 0;
    return fare(actualKm) - fare(quotedKm);
  }
}
