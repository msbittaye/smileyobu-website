import 'dart:math';

import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Google search, addresses and road distance through our server (Edge Function
/// "maps"); the Google key never sits in the app. Works only when signed in and
/// the server is configured; every method returns null on failure so callers
/// can fall back to the free OpenStreetMap services.
class GoogleMapsService {
  static SupabaseClient? get _client {
    try {
      final c = Supabase.instance.client;
      return c.auth.currentSession == null ? null : c;
    } catch (_) {
      return null;
    }
  }

  static bool get available => _client != null;

  /// One session per search (typing + choosing a place), so Google bills it as one.
  static String _session = _newSession();
  static String _newSession() {
    final r = Random.secure();
    return List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  static Future<Map<String, dynamic>?> _call(Map<String, dynamic> body) async {
    final client = _client;
    if (client == null) return null;
    try {
      final res = await client.functions.invoke('maps', body: body).timeout(const Duration(seconds: 12));
      final data = res.data;
      if (data is Map && data['error'] == null) return Map<String, dynamic>.from(data);
    } catch (_) {}
    return null;
  }

  static Future<List<GooglePlaceSuggestion>?> autocomplete(String input) async {
    final data = await _call({'action': 'autocomplete', 'input': input, 'session': _session});
    final list = data?['suggestions'];
    if (list is! List) return null;
    return [
      for (final s in list)
        if (s is Map && s['placeId'] is String)
          GooglePlaceSuggestion('${s['placeId']}', '${s['name'] ?? ''}', '${s['label'] ?? ''}'),
    ];
  }

  /// The position of a chosen suggestion. Ends the search session.
  static Future<({LatLng point, String address})?> details(String placeId) async {
    final data = await _call({'action': 'details', 'placeId': placeId, 'session': _session});
    _session = _newSession();
    final lat = data?['lat'], lng = data?['lng'];
    if (lat is! num || lng is! num) return null;
    return (point: LatLng(lat.toDouble(), lng.toDouble()), address: '${data?['address'] ?? ''}');
  }

  static Future<String?> reverse(LatLng p) async {
    final data = await _call({'action': 'reverse', 'lat': p.latitude, 'lng': p.longitude});
    final a = data?['address'];
    return a is String && a.trim().isNotEmpty ? a.trim() : null;
  }

  /// Several drop-offs: the best order and each road distance (stops are in riding order).
  static Future<({double km, List<LatLng> points, List<({int index, double km, double directKm})> stops})?> trip(
      LatLng pickup, List<LatLng> drops) async {
    final data = await _call({
      'action': 'trip',
      'pickup': {'lat': pickup.latitude, 'lng': pickup.longitude},
      'stops': [for (final p in drops) {'lat': p.latitude, 'lng': p.longitude}],
    });
    final km = data?['km'], list = data?['stops'], poly = data?['polyline'];
    if (km is! num || list is! List) return null;
    final stops = <({int index, double km, double directKm})>[];
    for (final s in list) {
      if (s is! Map) return null;
      final index = s['index'], leg = s['leg_km'], direct = s['direct_km'];
      if (index is! num || leg is! num || direct is! num || index < 0 || index >= drops.length) return null;
      stops.add((index: index.toInt(), km: leg.toDouble(), directKm: direct.toDouble()));
    }
    return (km: km.toDouble(), stops: stops, points: [
      if (poly is List)
        for (final p in poly)
          if (p is List && p.length >= 2 && p[0] is num && p[1] is num)
            LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble()),
    ]);
  }

  /// [traffic]: use today's traffic and the fastest road (live route only).
  static Future<({double km, int minutes, List<LatLng> points})?> route(List<LatLng> stops,
      {bool traffic = false}) async {
    final data = await _call({
      'action': 'route',
      'traffic': traffic,
      'points': [for (final p in stops) {'lat': p.latitude, 'lng': p.longitude}],
    });
    final km = data?['km'], minutes = data?['minutes'], poly = data?['polyline'];
    if (km is! num || km <= 0) return null;
    final points = <LatLng>[
      if (poly is List)
        for (final p in poly)
          if (p is List && p.length >= 2 && p[0] is num && p[1] is num)
            LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble()),
    ];
    return (km: km.toDouble(), minutes: minutes is num ? minutes.toInt() : 0, points: points);
  }
}

class GooglePlaceSuggestion {
  const GooglePlaceSuggestion(this.placeId, this.name, this.label);
  final String placeId, name, label;
}
