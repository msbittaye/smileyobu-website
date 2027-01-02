import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:latlong2/latlong.dart';
import 'coverage_service.dart';
import 'google_maps_service.dart';
import 'settlement_service.dart';

class SettlementSuggestion {
  const SettlementSuggestion(this.name, this.label, this.point, this.source, {this.placeId});
  final String name, label, source;
  final LatLng? point;
  /// Google place still to be looked up when chosen (point is null until then).
  final String? placeId;

  /// The suggestion with its map position (Google places are looked up now).
  Future<SettlementSuggestion?> resolve() async {
    if (point != null || placeId == null) return this;
    final d = await GoogleMapsService.details(placeId!);
    if (d == null) return null;
    return SettlementSuggestion(name, label, d.point, source);
  }
}

/// Prototype endpoint only. Photon supports autocomplete; public Nominatim does not.
/// Replace the demo endpoint with an approved hosted/self-hosted Photon service
/// before production. Never use search results as proof of service coverage.
class LiveSettlementService {
  static const endpoint = String.fromEnvironment('PHOTON_URL', defaultValue: 'https://photon.komoot.io');
  /// The position of a typed name that was not chosen from the list: only a place with exactly this name,
  /// and only inside the delivery area. Null = not known, the customer sets the pin.
  static Future<LatLng?> exactMatch(String name) async {
    String plain(String v) => v.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final wanted = plain(name);
    if (wanted.length < 3) return null;
    try {
      final same = (await search(name)).where((s) => plain(s.name) == wanted).take(3);
      for (final s in same) {
        final point = (await s.resolve())?.point;
        if (point != null && await CoverageService.check(point) == CoverageStatus.inside) return point;
      }
    } catch (_) {}
    return null;
  }

  static Future<List<SettlementSuggestion>> search(String query) async {
    final term = query.trim();
    if (term.length < 3) return [];
    final local = <SettlementSuggestion>[];
    try {
      for (final r in await SettlementService.all()) {
        if ([r.name, ...r.alternativeNames, r.lga, r.region]
            .any((s) => s.toLowerCase().contains(term.toLowerCase()))) {
          local.add(SettlementSuggestion(r.name, r.administrativeLabel, r.point, 'Offline settlement list'));
        }
      }
    } catch (_) { /* Online search can still work when the asset is unavailable. */ }
    // Google first (best coverage of Gambian places); OpenStreetMap if Google is unavailable.
    final google = await GoogleMapsService.autocomplete(term);
    if (google != null && google.isNotEmpty) {
      return [
        for (final g in google) SettlementSuggestion(g.name.isEmpty ? g.label : g.name, g.label, null, 'Google', placeId: g.placeId),
        ...local.take(3),
      ];
    }
    final online = <SettlementSuggestion>[];
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final base = Uri.parse(endpoint);
      if (base.scheme != 'https') throw const FormatException('Photon endpoint must use HTTPS');
      final uri = base.replace(path: '${base.path.replaceFirst(RegExp(r'/$'), '')}/api', queryParameters: {
        'q': term, 'limit': '8', 'lat': '13.45', 'lon': '-16.65', 'lang': 'en',
      });
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 6));
      req.headers.set(HttpHeaders.userAgentHeader, 'SmileYobuPrototype/1.0');
      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final body = jsonDecode(await utf8.decoder.bind(res).join());
        if (body is Map && body['features'] is List) {
          for (final feature in body['features'] as List) {
            if (feature is! Map || feature['properties'] is! Map || feature['geometry'] is! Map) continue;
            final p = feature['properties'] as Map;
            final country = '${p['countrycode'] ?? ''}'.toLowerCase();
            if (country != 'gm') continue;
            final name = '${p['name'] ?? ''}'.trim();
            final coords = (feature['geometry'] as Map)['coordinates'];
            if (name.isEmpty || coords is! List || coords.length < 2 || coords[0] is! num || coords[1] is! num) continue;
            final lat = (coords[1] as num).toDouble(), lon = (coords[0] as num).toDouble();
            if (lat < -90 || lat > 90 || lon < -180 || lon > 180) continue;
            final parts = <String>[name];
            for (final k in ['district', 'city', 'state']) {
              final v = '${p[k] ?? ''}'.trim();
              if (v.isNotEmpty && !parts.any((s) => s.toLowerCase() == v.toLowerCase())) parts.add(v);
            }
            online.add(SettlementSuggestion(name, parts.join(', '), LatLng(lat, lon), 'OpenStreetMap / Photon'));
          }
        }
      }
    } catch (_) { /* Local suggestions remain usable during an outage. */ }
    finally { client.close(force: true); }
    final combined = <SettlementSuggestion>[];
    final seen = <String>{};
    for (final item in [...online, ...local]) {
      final key = '${item.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '')}|${item.label.toLowerCase().contains('kanifing') ? 'km' : item.label.toLowerCase().contains('west coast') ? 'wcr' : item.label.toLowerCase().contains('banjul') ? 'banjul' : ''}';
      if (seen.add(key)) combined.add(item);
    }
    return combined.take(12).toList();
  }
}
