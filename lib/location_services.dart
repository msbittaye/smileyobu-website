import 'dart:convert';
import 'dart:io';
import 'package:latlong2/latlong.dart';

import 'google_maps_service.dart';
import 'validators.dart';

class PlusCodeDecoder {
  static const alphabet = '23456789CFGHJMPQRVWX';
  static const _steps = [20.0, 1.0, 0.05, 0.0025, 0.000125];

  /// The middle of our delivery area. A short code such as 98GW+HWM is always the place nearest to it:
  /// the next place with the same short code is more than 100 km away.
  static const _centre = LatLng(13.40, -16.65);

  /// The position of a Plus Code, full (7C558GW…+…) or short. Null = not a Plus Code.
  static LatLng? decode(String input) {
    final code = LocationValidators.plusCodeOf(input);
    if (code == null) return null;
    final plus = code.indexOf('+');
    if (plus == 8) return _full(code);
    // The missing first digits come from the middle of our area …
    var lat = _centre.latitude + 90, lon = _centre.longitude + 180;
    final start = StringBuffer();
    for (var i = 0; i < (8 - plus) ~/ 2; i++) {
      final a = (lat / _steps[i]).floor(), b = (lon / _steps[i]).floor();
      start..write(alphabet[a])..write(alphabet[b]);
      lat -= a * _steps[i];
      lon -= b * _steps[i];
    }
    final p = _full('$start$code');
    // … and the neighbouring square is taken when it is nearer.
    final size = _steps[(8 - plus) ~/ 2 - 1];
    double near(double value, double centre) =>
        value - centre > size / 2 ? value - size : centre - value > size / 2 ? value + size : value;
    return LatLng(near(p.latitude, _centre.latitude), near(p.longitude, _centre.longitude));
  }

  static LatLng _full(String code) {
    final digits = code.replaceAll('+', '');
    var lat = -90.0;
    var lon = -180.0;
    const steps = _steps;
    for (var i = 0; i < 5; i++) {
      lat += alphabet.indexOf(digits[2 * i]) * steps[i];
      lon += alphabet.indexOf(digits[2 * i + 1]) * steps[i];
    }
    return LatLng(lat + steps.last / 2, lon + steps.last / 2);
  }
}

class RoadQuote {
  final double km;
  final double dalasi;
  const RoadQuote(this.km, this.dalasi);
}

class RoutingService {
  // Public demo endpoint: development only, subject to rate limits/availability.
  // Replace with a contracted provider or your own server for production.
  static const baseUrl = String.fromEnvironment(
    'SPECTRUM_ROUTING_URL',
    defaultValue: 'https://router.project-osrm.org',
  );

  static final Map<String, Future<List<LatLng>?>> _routeCache = {};

  /// The road path between two points, for drawing on a map. Returns null
  /// when no route can be fetched (the map then shows a dotted straight line).
  static Future<List<LatLng>?> routePoints(LatLng start, LatLng end) => routeThrough([start, end]);

  /// Road path visiting [stops] in order (2 or more points).
  static Future<List<LatLng>?> routeThrough(List<LatLng> stops) {
    if (stops.length < 2) return Future.value(null);
    final key = stops.map((p) => '${p.latitude.toStringAsFixed(5)},${p.longitude.toStringAsFixed(5)}').join(';');
    return _routeCache.putIfAbsent(key, () async {
      final path = stops.map((p) => '${p.longitude},${p.latitude}').join(';');
      final uri = Uri.parse('$baseUrl/route/v1/driving/$path'
          '?overview=full&geometries=geojson&alternatives=false&steps=false');
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
      try {
        final request = await client.getUrl(uri).timeout(const Duration(seconds: 15));
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        final response = await request.close().timeout(const Duration(seconds: 20));
        if (response.statusCode != 200) return null;
        final body = jsonDecode(await utf8.decoder.bind(response).join());
        if (body is! Map || body['code'] != 'Ok' || body['routes'] is! List || (body['routes'] as List).isEmpty) return null;
        final geometry = (body['routes'] as List).first['geometry'];
        final coordinates = geometry is Map ? geometry['coordinates'] : null;
        if (coordinates is! List || coordinates.length < 2) return null;
        final points = <LatLng>[];
        for (final c in coordinates) {
          if (c is List && c.length >= 2 && c[0] is num && c[1] is num) {
            points.add(LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()));
          }
        }
        return points.length < 2 ? null : points;
      } catch (_) {
        return null;
      } finally {
        client.close(force: true);
      }
    }).then((points) {
      if (points == null) _routeCache.remove(key); // Allow a later retry.
      return points;
    });
  }

  /// Road distance for the price: Google first, the free OSRM server as a fallback.
  static Future<double> roadDistanceKm(LatLng start, LatLng end) async {
    final google = await GoogleMapsService.route([start, end]);
    if (google != null) return google.km;
    return _osrmDistanceKm(start, end);
  }

  static Future<double> _osrmDistanceKm(LatLng start, LatLng end) async {
    final uri = Uri.parse('$baseUrl/route/v1/driving/'
        '${start.longitude},${start.latitude};${end.longitude},${end.latitude}'
        '?overview=false&alternatives=false&steps=false');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 15));
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) throw const FormatException('Routing service unavailable');
      final body = jsonDecode(await utf8.decoder.bind(response).join());
      if (body is! Map || body['code'] != 'Ok' || body['routes'] is! List ||
          (body['routes'] as List).isEmpty) {
        throw const FormatException('No road route found');
      }
      final metres = (body['routes'][0]['distance'] as num).toDouble();
      if (!metres.isFinite || metres < 0) throw const FormatException('Invalid route distance');
      return metres / 1000;
    } finally {
      client.close(force: true);
    }
  }
}
