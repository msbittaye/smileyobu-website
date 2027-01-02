import 'dart:convert';
import 'dart:io';
import 'package:latlong2/latlong.dart';

import 'google_maps_service.dart';
import 'nominatim_gate.dart';

/// Development-only OpenStreetMap Nominatim lookup. Coordinates are sent to a
/// third-party server. Replace with a contracted service/backend for production.
class ReverseGeocodingService {
  static final Map<String, Future<String?>> _cache = {};

  static Future<String?> describe(LatLng point) {
    if (!point.latitude.isFinite || !point.longitude.isFinite ||
        point.latitude < -90 || point.latitude > 90 ||
        point.longitude < -180 || point.longitude > 180) {
      return Future<String?>.value(null);
    }
    final key = '${point.latitude.toStringAsFixed(6)},${point.longitude.toStringAsFixed(6)}';
    return _cache.putIfAbsent(key, () {
      // Google first; OpenStreetMap Nominatim if Google is unavailable.
      final Future<String?> result = () async {
        final g = await GoogleMapsService.reverse(point);
        if (g != null) return g;
        return NominatimGate.run(() => _lookup(point));
      }();
      return result.then((value) {
        if (value == null) _cache.remove(key); // Allow later retry after failures.
        return value;
      });
    });
  }

  static Future<String?> _lookup(LatLng point) async {
    final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
      'format': 'jsonv2', 'lat': point.latitude.toString(),
      'lon': point.longitude.toString(), 'zoom': '18', 'addressdetails': '1',
      'accept-language': 'en',
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 10));
      request.headers.set(HttpHeaders.userAgentHeader,
          'SmileYobuPrototype/1.0 (development testing; replace with genuine contact before deployment)');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(await utf8.decoder.bind(response).join());
      if (data is! Map || data['address'] is! Map) return null;
      final address = data['address'] as Map;
      String first(List<String> keys) {
        for (final key in keys) {
          final v = address[key];
          if (v is String && v.trim().isNotEmpty) return v.trim();
        }
        return '';
      }
      final locality = first(['city', 'town', 'village', 'municipality', 'hamlet', 'suburb', 'county']);
      final neighbourhood = first(['neighbourhood', 'quarter', 'city_district', 'suburb']);
      final road = first(['road', 'pedestrian', 'residential', 'footway']);
      final region = first(['state', 'region']);
      final parts = <String>[];
      for (final value in [road, neighbourhood, locality, region]) {
        if (value.isNotEmpty && !parts.any((p) => p.toLowerCase() == value.toLowerCase())) parts.add(value);
      }
      // Never present a nearby named object or country alone as an exact address.
      return parts.isEmpty ? null : parts.join(', ');
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
