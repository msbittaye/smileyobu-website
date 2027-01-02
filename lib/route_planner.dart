import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'dispatch_policy.dart';

/// Travel assumptions used until live road routing and rider GPS are
/// connected. All values are deliberately simple and easy to adjust.
class RouteRules {
  /// Straight-line distance is multiplied by this to approximate road distance.
  static const double roadFactor = 1.35;

  /// Average motorcycle speed in towns, including junctions and traffic.
  static const double averageSpeedKmh = 30;

  /// Time spent at each pickup or drop-off (parking, handover, payment).
  static const double stopMinutes = 3;

  /// "Minor detour" allowance: a stop may sit up to this far behind the
  /// furthest point already reached along the direction of travel.
  static const double detourToleranceKm = 1.5;

  /// Carrying capacity of one motorcycle in parcel units
  /// (Small = 1, Medium = 2, Large = 3, Not sure = 2).
  static const int parcelCapacityUnits = 4;

  static int loadForSize(String? size) => switch (size) {
        'Small' => 1,
        'Medium' => 2,
        'Large' => 3,
        _ => 2,
      };
}

/// One pickup or drop-off on a rider's route.
class RouteStop {
  const RouteStop({required this.reference, required this.isPickup,
    required this.point, required this.load, this.label = ''});
  final String reference;
  final bool isPickup;
  final LatLng point;
  final int load;
  final String label;
  String get key => '$reference|${isPickup ? 'P' : 'D'}';
}

/// Result of fitting a new delivery into a rider's remaining route.
class InsertionResult {
  const InsertionResult({required this.stops, required this.pickupEtaMinutes,
    required this.maxExistingDelayMinutes, required this.totalMinutes});
  final List<RouteStop> stops;
  final double pickupEtaMinutes;
  final double maxExistingDelayMinutes;
  final double totalMinutes;
}

class RoutePlanner {
  static double straightKm(LatLng a, LatLng b) {
    const earthKm = 6371.0;
    final dLat = (b.latitude - a.latitude) * math.pi / 180;
    final dLng = (b.longitude - a.longitude) * math.pi / 180;
    final lat1 = a.latitude * math.pi / 180;
    final lat2 = b.latitude * math.pi / 180;
    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) * math.cos(lat2) * math.sin(dLng / 2) * math.sin(dLng / 2);
    return 2 * earthKm * math.asin(math.min(1.0, math.sqrt(h)));
  }

  static double roadKm(LatLng a, LatLng b) => straightKm(a, b) * RouteRules.roadFactor;

  static double travelMinutes(LatLng a, LatLng b) =>
      roadKm(a, b) / RouteRules.averageSpeedKmh * 60;

  /// Minutes from now until the rider arrives at each stop.
  static List<double> arrivals(LatLng start, List<RouteStop> stops) {
    var elapsed = 0.0;
    var current = start;
    final result = <double>[];
    for (final stop in stops) {
      elapsed += travelMinutes(current, stop.point);
      result.add(elapsed);
      elapsed += RouteRules.stopMinutes;
      current = stop.point;
    }
    return result;
  }

  /// Distance (km) of [p] along the line from [origin] towards [axisEnd].
  static double progressKm(LatLng origin, LatLng axisEnd, LatLng p) {
    final k = math.cos(origin.latitude * math.pi / 180);
    double x(LatLng q) => (q.longitude - origin.longitude) * 111.32 * k;
    double y(LatLng q) => (q.latitude - origin.latitude) * 110.57;
    final ax = x(axisEnd), ay = y(axisEnd);
    final length = math.sqrt(ax * ax + ay * ay);
    if (length < 1e-9) return 0;
    return (x(p) * ax + y(p) * ay) / length;
  }

  /// For each stop: does it lie more than a minor detour behind the furthest
  /// point already reached along the route's direction?
  static List<bool> backtracks(LatLng start, LatLng axisEnd, List<RouteStop> stops) {
    var furthest = 0.0;
    final result = <bool>[];
    for (final stop in stops) {
      final p = progressKm(start, axisEnd, stop.point);
      result.add(p < furthest - RouteRules.detourToleranceKm);
      furthest = math.max(furthest, p);
    }
    return result;
  }

  /// True when adding the new stops does not make the rider turn back against
  /// the direction of their existing route (minor detours allowed). Only the
  /// new delivery is judged, so an existing route is never held against it.
  static bool forwardOnly(LatLng start, List<RouteStop> existing, List<RouteStop> candidate,
      {Set<RouteStop> newStops = const {}}) {
    if (existing.isEmpty) return true; // An idle rider has no direction yet.
    final axisEnd = existing.last.point;
    // When the remaining route is very short the direction is not meaningful.
    if (straightKm(start, axisEnd) < RouteRules.detourToleranceKm) return true;
    final before = backtracks(start, axisEnd, existing).where((b) => b).length;
    final after = backtracks(start, axisEnd, candidate);
    for (var i = 0; i < candidate.length; i++) {
      if (after[i] && newStops.any((s) => identical(s, candidate[i]))) return false;
    }
    return after.where((b) => b).length <= before;
  }

  static bool withinCapacity(int initialLoad, List<RouteStop> stops) {
    var load = initialLoad;
    if (load > RouteRules.parcelCapacityUnits) return false;
    for (final stop in stops) {
      load += stop.isPickup ? stop.load : -stop.load;
      if (load > RouteRules.parcelCapacityUnits) return false;
    }
    return true;
  }

  /// Tries every position for the new pickup and drop-off (pickup first) and
  /// returns the best plan that respects all multi-order rules, or null.
  static InsertionResult? tryInsert({
    required LatLng start,
    required List<RouteStop> existing,
    required RouteStop pickup,
    required RouteStop drop,
    required int initialLoad,
    required int activeOrders,
  }) {
    if (activeOrders >= SpectrumDispatchPolicy.maxActiveOrders) return null;
    final base = arrivals(start, existing);
    InsertionResult? best;
    for (var i = 0; i <= existing.length; i++) {
      for (var j = i; j <= existing.length; j++) {
        final candidate = [...existing];
        candidate.insert(i, pickup);
        candidate.insert(j + 1, drop);
        if (!withinCapacity(initialLoad, candidate)) continue;
        if (!forwardOnly(start, existing, candidate, newStops: {pickup, drop})) continue;
        final times = arrivals(start, candidate);
        var maxDelay = 0.0;
        var k = 0;
        for (var idx = 0; idx < candidate.length; idx++) {
          if (identical(candidate[idx], pickup) || identical(candidate[idx], drop)) continue;
          maxDelay = math.max(maxDelay, times[idx] - base[k]);
          k++;
        }
        if (maxDelay > SpectrumDispatchPolicy.maxAdditionalDelayMinutes) continue;
        final result = InsertionResult(
          stops: candidate,
          pickupEtaMinutes: times[i],
          maxExistingDelayMinutes: maxDelay,
          totalMinutes: times.last,
        );
        if (best == null ||
            result.pickupEtaMinutes < best.pickupEtaMinutes - 0.01 ||
            ((result.pickupEtaMinutes - best.pickupEtaMinutes).abs() <= 0.01 &&
                result.totalMinutes < best.totalMinutes)) {
          best = result;
        }
      }
    }
    return best;
  }
}
