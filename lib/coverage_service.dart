import 'dart:convert';
import 'dart:io';
import 'package:latlong2/latlong.dart';

import 'nominatim_gate.dart';

/// Development-stage administrative coverage lookup. This is NOT a surveyed
/// polygon boundary: unknown/failed lookups remain unverified, never approved.
/// Replace with independently checked district polygons before production.
enum CoverageStatus { inside, outside, unverified }

class CoverageService {
  static final Map<String, Future<CoverageStatus>> _cache = {};

  /// Conservative offline core: the built-up Banjul–Kanifing–Kombo strip,
  /// well clear of Foni (further east), the north bank (further north) and
  /// the Senegal border (further south). Points outside it are still checked
  /// online. This is a safe inner box, not the full service-area boundary.
  static bool inOfflineCore(LatLng p) =>
      p.latitude >= 13.17 && p.latitude <= 13.47 && p.longitude >= -16.83 && p.longitude <= -16.55;

  static Future<bool> allows(LatLng point) async =>
      await check(point) == CoverageStatus.inside;

  static Future<CoverageStatus> check(LatLng point) {
    if (!point.latitude.isFinite || !point.longitude.isFinite ||
        point.latitude < -90 || point.latitude > 90 ||
        point.longitude < -180 || point.longitude > 180) {
      return Future.value(CoverageStatus.unverified);
    }
    // Exact bundled reference pins may be used offline for prototype testing.
    // This is NOT a radius-based service-area boundary.
    const referencePins = <LatLng>[
      LatLng(13.4549, -16.5790), // Banjul land reference
      LatLng(13.4425, -16.6817), // Serekunda CSV reference
      LatLng(13.4268375, -16.6740781), // Tallinding CSV reference
      LatLng(13.2714, -16.6494), // Brikama CSV reference
    ];
    final distance = const Distance();
    if (referencePins.any((pin) => distance.as(LengthUnit.Meter, pin, point) < 3) || inOfflineCore(point)) {
      return Future.value(CoverageStatus.inside);
    }
    final key = '${point.latitude.toStringAsFixed(6)},${point.longitude.toStringAsFixed(6)}';
    return _cache.putIfAbsent(key, () {
      final result = NominatimGate.run(() => _lookup(point));
      return result.then((status) {
        if (status == CoverageStatus.unverified) _cache.remove(key);
        return status;
      });
    });
  }

  /// Public for deterministic tests. The district takes precedence over region:
  /// Foni is excluded even though it is part of West Coast Region.
  static CoverageStatus classifyAddress(Map<String, dynamic> address) {
    String normal(String? value) => (value ?? '').toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    final country = normal('${address['country_code'] ?? ''}');
    if (country != 'gm') {
      return country.isEmpty
        ? CoverageStatus.unverified : CoverageStatus.outside;
    }
    final district = normal([
      address['county'], address['state_district'], address['district'],
      address['municipality'], address['city_district'],
    ].where((v) => v != null).join(' '));
    final region = normal([
      address['state'], address['region'],
    ].where((v) => v != null).join(' '));
    final locality = normal([
      address['city'], address['town'], address['village'],
      address['suburb'], address['hamlet'],
    ].where((v) => v != null).join(' '));
    final combined = '$district $region $locality';
    if (RegExp(r'\bfoni\b').hasMatch(combined) ||
        RegExp(r'\bbulock\b|\bbolock\b').hasMatch(combined)) {
      return CoverageStatus.outside;
    }
    if (region.contains('north bank') || region.contains('lower river') ||
        region.contains('central river') || region.contains('upper river') ||
        district.contains('niumi') || district.contains('baddibu') ||
        district.contains('jokadu')) {
      return CoverageStatus.outside;
    }
    if (region.contains('banjul') || region.contains('kanifing') ||
        district.contains('banjul') || district.contains('kanifing') ||
        district.contains('serekunda') || district.contains('serrekunda') ||
        district.contains('bakau')) {
      return CoverageStatus.inside;
    }
    if (RegExp(r'\bkombo\b').hasMatch(district)) return CoverageStatus.inside;
    if (region.contains('west coast')) {
      // West Coast without a district is insufficient: it also contains Foni.
      return CoverageStatus.unverified;
    }
    return CoverageStatus.unverified;
  }

  static Future<CoverageStatus> _lookup(LatLng point) async {
    final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
      'format': 'jsonv2', 'lat': point.latitude.toString(),
      'lon': point.longitude.toString(), 'zoom': '10',
      'addressdetails': '1', 'accept-language': 'en',
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 10));
      request.headers.set(HttpHeaders.userAgentHeader,
          'SmileYobuPrototype/1.0 (development only; replace with identified production backend)');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return CoverageStatus.unverified;
      final data = jsonDecode(await utf8.decoder.bind(response).join());
      if (data is! Map || data['address'] is! Map) return CoverageStatus.unverified;
      return classifyAddress(Map<String, dynamic>.from(data['address'] as Map));
    } catch (_) {
      return CoverageStatus.unverified;
    } finally {
      client.close(force: true);
    }
  }
}
