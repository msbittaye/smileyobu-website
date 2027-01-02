import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dispatch_policy.dart';
import 'finance_service.dart';
import 'local_request_service.dart';
import 'route_planner.dart';
import 'service_hours.dart';

/// Test riders for the device-only preview. Each starts at a base and moves
/// to the last pickup or drop-off they completed.
class SimulatedRider {
  const SimulatedRider(this.id, this.name, this.baseName, this.base, this.motorcycle);
  final String id, name, baseName, motorcycle;
  final LatLng base;
}

class SpectrumRiders {
  static const all = <SimulatedRider>[
    SimulatedRider('rider-a', 'Rider A', 'Westfield, Serrekunda', LatLng(13.4486, -16.6800), 'MC-01'),
    SimulatedRider('rider-b', 'Rider B', 'Brikama', LatLng(13.2714, -16.6494), 'MC-02'),
    SimulatedRider('rider-c', 'Rider C', 'Banjul', LatLng(13.4549, -16.5790), 'MC-03'),
    SimulatedRider('rider-d', 'Rider D', 'Brusubi', LatLng(13.4200, -16.7370), 'MC-04'),
  ];

  static SimulatedRider? byId(String? id) {
    for (final rider in all) {
      if (rider.id == id) return rider;
    }
    return null;
  }

  static String nameOf(String? id) => byId(id)?.name ?? 'Unknown rider';
}

class RiderCandidate {
  const RiderCandidate(this.rider, this.plan, this.activeOrders);
  final SimulatedRider rider;
  final InsertionResult plan;
  final int activeOrders;
}

/// Raised when a delivery offer is sent to a rider.
class OfferEvent {
  const OfferEvent(this.reference, this.riderId);
  final String reference, riderId;
}

/// Rider availability, route order and this phone's rider settings.
class RiderStateStore {
  static const storageKey = 'spectrum_rider_state_v1';
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static Map<String, dynamic> read(SharedPreferences prefs) {
    final raw = prefs.getString(storageKey);
    if (raw == null) return <String, dynamic>{};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  static Future<Map<String, dynamic>> load() async => read(await SharedPreferences.getInstance());

  static Future<void> update(void Function(Map<String, dynamic> state) action) async {
    final prefs = await SharedPreferences.getInstance();
    final state = read(prefs);
    action(state);
    await prefs.setString(storageKey, jsonEncode(state));
    changes.value++;
  }

  static Map<String, dynamic> _section(Map<String, dynamic> state, String name) {
    final value = state[name];
    if (value is Map<String, dynamic>) return value;
    final created = value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
    state[name] = created;
    return created;
  }

  static bool isOnline(Map<String, dynamic> state, String riderId) {
    final online = state['online'];
    if (online is Map && online[riderId] is bool) return online[riderId] as bool;
    return true; // Riders are online by default in the preview.
  }

  static List<String> routeOrder(Map<String, dynamic> state, String riderId) {
    final routes = state['routes'];
    if (routes is Map && routes[riderId] is List) {
      return (routes[riderId] as List).map((e) => '$e').toList();
    }
    return <String>[];
  }

  static String deviceRider(Map<String, dynamic> state) =>
      SpectrumRiders.byId('${state['deviceRider']}')?.id ?? SpectrumRiders.all.first.id;

  /// Testing convenience: alert for offers sent to any simulated rider.
  static bool alertAllRiders(Map<String, dynamic> state) => state['alertAllRiders'] != false;

  static Future<void> setOnline(String riderId, bool online) =>
      update((state) { _section(state, 'online')[riderId] = online; });
  static Future<void> setDeviceRider(String riderId) =>
      update((state) { state['deviceRider'] = riderId; });
  static Future<void> setAlertAllRiders(bool value) =>
      update((state) { state['alertAllRiders'] = value; });
  static void setRoute(Map<String, dynamic> state, String riderId, List<String> order) {
    _section(state, 'routes')[riderId] = order;
  }
}

/// Sequential nearest-rider dispatch with a 120-second offer per rider and
/// automatic fallback. Runs on this device only; the live version must run
/// the same rules on the server so that two phones cannot accept one order.
class DispatchService {
  static const offering = 'offering';
  static const assigned = 'assigned';
  static const noRider = 'no_rider';
  static const cancelled = 'cancelled';
  static const scheduled = 'scheduled';

  /// Scheduled deliveries are offered to riders this long before pickup.
  static const scheduleLead = Duration(minutes: 45);
  /// The customer is reminded this long before a scheduled pickup, unless
  /// they booked less than [reminderOnlyIfBookedBefore] ahead.
  static const scheduleReminder = Duration(hours: 1);
  static const reminderOnlyIfBookedBefore = Duration(hours: 2);

  static bool reminderPending(Map<String, dynamic> r) =>
      dispatchOf(r)?['state'] == scheduled && r['scheduleReminderAt'] != null &&
      r['scheduleConfirmedAt'] == null && r['cancelled'] != true;

  /// The customer answers the reminder: yes, go ahead.
  static Future<void> confirmScheduled(String reference) => LocalRequestService.transact<void>((records) {
    final r = _find(records, reference);
    r['scheduleConfirmedAt'] = DateTime.now().toIso8601String();
    _history(r, 'Customer confirmed the scheduled pickup', DateTime.now());
  });
  /// Booking window for scheduled deliveries.
  static const scheduleMinimumAhead = Duration(hours: 1);
  static const scheduleMaximumAhead = Duration(days: 7);

  /// Why [time] cannot be used as a scheduled pickup time, or null.
  static String? scheduleProblem(DateTime time, [DateTime? now]) {
    final current = now ?? DateTime.now();
    if (time.isBefore(current.add(scheduleMinimumAhead))) return 'Choose a time at least 1 hour from now.';
    if (time.isAfter(current.add(scheduleMaximumAhead))) return 'You can schedule up to 7 days ahead.';
    // The opening hours of SmileYobu (SQL 076).
    final hours = ServiceHours.now.value;
    if (!hours.isOpen(time)) {
      return 'We are closed at that time. We are open ${ServiceHours.clock(hours.opens)} – ${ServiceHours.clock(hours.closes)}.';
    }
    return null;
  }

  static DateTime? scheduledFor(Map<String, dynamic> r) => DateTime.tryParse('${r['scheduledFor'] ?? ''}');

  /// Saves a scheduled delivery; riders are offered it [scheduleLead] before pickup.
  static Future<void> scheduleDispatch(String reference, DateTime pickupTime) async {
    final problem = scheduleProblem(pickupTime);
    if (problem != null) throw ArgumentError(problem);
    await LocalRequestService.transact<void>((records) {
      final r = _find(records, reference);
      r['scheduledFor'] = pickupTime.toIso8601String();
      r['dispatch'] = <String, dynamic>{
        'state': scheduled,
        'offers': <dynamic>[],
        'message': 'Scheduled. We will find a rider shortly before the pickup time.',
      };
      _history(r, 'Scheduled for pickup at ${pickupTime.toIso8601String()}', DateTime.now());
    });
  }

  static final StreamController<OfferEvent> _offers = StreamController<OfferEvent>.broadcast();
  static Stream<OfferEvent> get offerStream => _offers.stream;
  static Timer? _ticker;
  static bool _ticking = false;

  static List<String> get _stages => LocalRequestService.stages;

  static int stageOf(Map<String, dynamic> r) {
    final index = _stages.indexOf('${r['status'] ?? _stages.first}');
    return index < 0 ? 0 : index;
  }

  static LatLng? _point(Object? lat, Object? lng) =>
      lat is num && lng is num ? LatLng(lat.toDouble(), lng.toDouble()) : null;
  static LatLng? pickupPoint(Map<String, dynamic> r) => _point(r['pickupLat'], r['pickupLng']);
  static LatLng? dropPoint(Map<String, dynamic> r) => _point(r['dropLat'], r['dropLng']);

  static Map<String, dynamic>? dispatchOf(Map<String, dynamic> r) {
    final value = r['dispatch'];
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      final copy = Map<String, dynamic>.from(value);
      r['dispatch'] = copy;
      return copy;
    }
    return null;
  }

  static List<Map<String, dynamic>> offersOf(Map<String, dynamic> r) {
    final offers = dispatchOf(r)?['offers'];
    if (offers is! List) return const [];
    return offers.whereType<Map>().map((o) => o is Map<String, dynamic> ? o : Map<String, dynamic>.from(o)).toList();
  }

  /// The pending offer waiting for a rider's answer, if any.
  static Map<String, dynamic>? currentOffer(Map<String, dynamic> r) {
    final d = dispatchOf(r);
    if (d == null || d['state'] != offering) return null;
    final offers = d['offers'];
    if (offers is! List || offers.isEmpty) return null;
    final last = offers.last;
    if (last is Map<String, dynamic> && last['status'] == 'pending') return last;
    return null;
  }

  static DateTime? expiresAt(Map<String, dynamic> offer) => DateTime.tryParse('${offer['expiresAt'] ?? ''}');

  static int secondsLeft(Map<String, dynamic> offer, [DateTime? now]) {
    final expiry = expiresAt(offer);
    if (expiry == null) return 0;
    final left = expiry.difference(now ?? DateTime.now()).inMilliseconds / 1000;
    return left <= 0 ? 0 : left.ceil();
  }

  static bool isActiveFor(Map<String, dynamic> r, String riderId) {
    final stage = stageOf(r);
    return r['assignedRiderId'] == riderId && r['offerDecision'] == 'accepted' &&
        r['riderReleased'] != true && r['cancelled'] != true && stage >= 1 && stage < _stages.length - 1;
  }

  /// Rider's assumed position: last completed stop, otherwise their base.
  static LatLng positionOf(SimulatedRider rider, List<Map<String, dynamic>> records) {
    DateTime? latest;
    var position = rider.base;
    for (final r in records) {
      if (r['assignedRiderId'] != rider.id || r['offerDecision'] != 'accepted') continue;
      final collected = DateTime.tryParse('${r['collectedAt'] ?? ''}');
      final pickup = pickupPoint(r);
      if (collected != null && pickup != null && (latest == null || collected.isAfter(latest))) {
        latest = collected;
        position = pickup;
      }
      final completed = DateTime.tryParse('${r['completedAt'] ?? ''}');
      final drop = dropPoint(r);
      if (completed != null && drop != null && (latest == null || completed.isAfter(latest))) {
        latest = completed;
        position = drop;
      }
    }
    return position;
  }

  static int loadOf(Map<String, dynamic> r) => RouteRules.loadForSize('${r['size'] ?? ''}');

  /// Remaining stops of [active] deliveries, in the order the rider accepted.
  static List<RouteStop> remainingStops(List<Map<String, dynamic>> active, List<String> order) {
    final stops = <String, RouteStop>{};
    for (final r in active) {
      final p = pickupPoint(r), d = dropPoint(r);
      if (p == null || d == null) continue;
      final ref = '${r['reference']}';
      final stage = stageOf(r);
      if (stage < 3) {
        stops['$ref|P'] = RouteStop(reference: ref, isPickup: true, point: p, load: loadOf(r), label: '${r['pickup'] ?? ''}');
      }
      if (stage < 5) {
        stops['$ref|D'] = RouteStop(reference: ref, isPickup: false, point: d, load: loadOf(r), label: '${r['destination'] ?? ''}');
      }
    }
    final result = <RouteStop>[];
    for (final key in order) {
      final stop = stops.remove(key);
      if (stop != null) result.add(stop);
    }
    // Stops missing from the saved order (older data): pickups first.
    result.addAll(stops.values.where((s) => s.isPickup));
    result.addAll(stops.values.where((s) => !s.isPickup));
    return result;
  }

  static List<Map<String, dynamic>> activeFor(String riderId, List<Map<String, dynamic>> records) =>
      records.where((r) => isActiveFor(r, riderId)).toList();

  static int carriedLoad(List<Map<String, dynamic>> active) =>
      active.where((r) => stageOf(r) >= 3).fold(0, (sum, r) => sum + loadOf(r));

  static RiderCandidate? evaluate(SimulatedRider rider, Map<String, dynamic> r,
      List<Map<String, dynamic>> records, Map<String, dynamic> state) {
    if (!RiderStateStore.isOnline(state, rider.id)) return null;
    final p = pickupPoint(r), d = dropPoint(r);
    if (p == null || d == null) return null;
    final ref = '${r['reference']}';
    final active = records.where((x) => x['reference'] != ref && isActiveFor(x, rider.id)).toList();
    final plan = RoutePlanner.tryInsert(
      start: positionOf(rider, records),
      existing: remainingStops(active, RiderStateStore.routeOrder(state, rider.id)),
      pickup: RouteStop(reference: ref, isPickup: true, point: p, load: loadOf(r), label: '${r['pickup'] ?? ''}'),
      drop: RouteStop(reference: ref, isPickup: false, point: d, load: loadOf(r), label: '${r['destination'] ?? ''}'),
      initialLoad: carriedLoad(active),
      activeOrders: active.length,
    );
    if (plan == null || plan.pickupEtaMinutes > SpectrumDispatchPolicy.preferredPickupEtaMinutes) return null;
    return RiderCandidate(rider, plan, active.length);
  }

  /// Eligible riders, quickest to the pickup first.
  static List<RiderCandidate> rank(Map<String, dynamic> r, List<Map<String, dynamic>> records,
      Map<String, dynamic> state, {Set<String> exclude = const {}}) {
    final list = <RiderCandidate>[];
    for (final rider in SpectrumRiders.all) {
      if (exclude.contains(rider.id)) continue;
      final candidate = evaluate(rider, r, records, state);
      if (candidate != null) list.add(candidate);
    }
    list.sort((a, b) {
      final eta = a.plan.pickupEtaMinutes.compareTo(b.plan.pickupEtaMinutes);
      return eta != 0 ? eta : a.activeOrders.compareTo(b.activeOrders);
    });
    return list;
  }

  static Map<String, dynamic> _find(List<Map<String, dynamic>> records, String reference) {
    final index = records.indexWhere((r) => r['reference'] == reference);
    if (index < 0) throw StateError('Delivery not found on this device');
    return records[index];
  }

  static void _history(Map<String, dynamic> r, String text, DateTime now) {
    final events = (r['statusHistory'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    r['statusHistory'] = [...events, '${now.toIso8601String()} | $text'];
  }

  static String _minutes(double value) => value.round().toString();

  /// Offers [r] to the best rider not yet tried in this round.
  static void _offerNext(Map<String, dynamic> r, List<Map<String, dynamic>> records,
      Map<String, dynamic> state, DateTime now, List<OfferEvent> events) {
    final d = dispatchOf(r)!;
    final offers = (d['offers'] as List?) ?? <dynamic>[];
    d['offers'] = offers;
    final roundStart = (d['roundStart'] as num?)?.toInt() ?? 0;
    final tried = <String>{
      for (final o in offers.skip(roundStart)) if (o is Map) '${o['riderId']}',
    };
    d['lastSearchAt'] = now.toIso8601String();
    final ranked = rank(r, records, state, exclude: tried);
    if (ranked.isEmpty) {
      if (d['state'] != noRider) {
        _history(r, 'No eligible rider within ${SpectrumDispatchPolicy.preferredPickupEtaMinutes.round()} minutes of the pickup; still searching', now);
      }
      d['state'] = noRider;
      d['message'] = 'No rider is available within 30 minutes of the pickup yet. We are still searching and will offer it as soon as a rider is free.';
      return;
    }
    final best = ranked.first;
    final eta = best.plan.pickupEtaMinutes;
    offers.add(<String, dynamic>{
      'riderId': best.rider.id,
      'riderName': best.rider.name,
      'offeredAt': now.toIso8601String(),
      'expiresAt': now.add(const Duration(seconds: SpectrumDispatchPolicy.offerSeconds)).toIso8601String(),
      'status': 'pending',
      'pickupEtaMinutes': (eta * 10).round() / 10,
      'addedDelayMinutes': (best.plan.maxExistingDelayMinutes * 10).round() / 10,
      'activeOrdersAtOffer': best.activeOrders,
    });
    d['state'] = offering;
    d['message'] = 'Offered to ${best.rider.name}, about ${_minutes(eta)} min from the pickup. Waiting up to 2 minutes for a reply.';
    _history(r, 'Offered to ${best.rider.name} (pickup in about ${_minutes(eta)} min'
        '${best.activeOrders > 0 ? ', combined with ${best.activeOrders} current deliver${best.activeOrders == 1 ? 'y' : 'ies'}' : ''})', now);
    events.add(OfferEvent('${r['reference']}', best.rider.id));
  }

  static void _emit(List<OfferEvent> events) {
    for (final event in events) {
      _offers.add(event);
    }
  }

  /// Starts (or restarts, after "no rider") automatic dispatch for a request.
  static Future<void> startDispatch(String reference, {DateTime? now}) async {
    final current = now ?? DateTime.now();
    final state = await RiderStateStore.load();
    final events = <OfferEvent>[];
    await LocalRequestService.transact<void>((records) {
      final r = _find(records, reference);
      if (r['cancelled'] == true) throw StateError('This delivery was cancelled.');
      if (r['offerDecision'] == 'accepted') throw StateError('A rider has already accepted this delivery.');
      if (r['status'] == _stages.last) throw StateError('This delivery is already completed.');
      final existing = dispatchOf(r);
      if (existing != null && existing['state'] == offering && currentOffer(r) != null) return;
      final offers = (existing?['offers'] as List?) ?? <dynamic>[];
      r['dispatch'] = <String, dynamic>{
        'state': offering,
        'startedAt': current.toIso8601String(),
        'offers': offers,
        'roundStart': offers.length, // a new round: every rider may be offered again
      };
      if (pickupPoint(r) == null || dropPoint(r) == null) {
        final d = dispatchOf(r)!;
        d['state'] = noRider;
        d['message'] = 'This older request has no map coordinates, so riders cannot be ranked automatically. Please create a new request.';
        return;
      }
      _history(r, 'Automatic dispatch started', current);
      _offerNext(r, records, state, current, events);
    });
    _emit(events);
  }

  /// Expires unanswered offers and retries "no rider" requests. Safe to call
  /// often; it only saves when something changed.
  static Future<void> processTimeouts({DateTime? now}) async {
    if (_ticking) return;
    _ticking = true;
    try {
      final current = now ?? DateTime.now();
      final state = await RiderStateStore.load();
      final events = <OfferEvent>[];
      await LocalRequestService.transact<bool>((records) {
        var changed = false;
        for (final r in records) {
          final d = dispatchOf(r);
          if (d == null) continue;
          if (d['state'] == offering) {
            final offer = currentOffer(r);
            if (offer == null) {
              _offerNext(r, records, state, current, events);
              changed = true;
              continue;
            }
            final expiry = expiresAt(offer);
            if (expiry != null && !current.isBefore(expiry)) {
              offer['status'] = 'expired';
              offer['decidedAt'] = current.toIso8601String();
              _history(r, '${offer['riderName']} did not respond within 2 minutes; offer expired', current);
              _offerNext(r, records, state, current, events);
              changed = true;
            }
          } else if (d['state'] == scheduled && r['cancelled'] != true) {
            final pickupTime = scheduledFor(r);
            final booked = DateTime.tryParse('${r['createdAt'] ?? ''}');
            final remind = booked == null || booked.isBefore(pickupTime?.subtract(reminderOnlyIfBookedBefore) ?? booked);
            if (pickupTime != null && remind && r['scheduleReminderAt'] == null &&
                !current.isBefore(pickupTime.subtract(scheduleReminder))) {
              // Ask the customer whether they still want it; no answer means go ahead.
              r['scheduleReminderAt'] = current.toIso8601String();
              _history(r, 'Reminder sent to the customer about the scheduled pickup', current);
              changed = true;
            }
            if (pickupTime != null && !current.isBefore(pickupTime.subtract(scheduleLead))) {
              d['state'] = offering;
              d['roundStart'] = ((d['offers'] as List?) ?? const []).length;
              d['startedAt'] = current.toIso8601String();
              _history(r, 'Scheduled pickup is near: automatic dispatch started', current);
              _offerNext(r, records, state, current, events);
              changed = true;
            }
          } else if (d['state'] == noRider && pickupPoint(r) != null && r['offerDecision'] != 'accepted') {
            final last = DateTime.tryParse('${d['lastSearchAt'] ?? ''}');
            if (last == null || current.difference(last).inSeconds >= 30) {
              _offerNext(r, records, state, current, events);
              changed = true;
            }
          }
        }
        return changed;
      }, persistIf: (changed) => changed);
      _emit(events);
    } catch (e) {
      debugPrint('SmileYobu dispatch check failed: $e');
    } finally {
      _ticking = false;
    }
  }

  /// Checks offers every 2 seconds while the app is open.
  static void startTicker() {
    _ticker ??= Timer.periodic(const Duration(seconds: 2), (_) => processTimeouts());
  }

  /// Returns null on success, otherwise a message for the rider.
  static Future<String?> accept(String reference, String riderId, {DateTime? now}) async {
    final current = now ?? DateTime.now();
    final state = await RiderStateStore.load();
    final rates = await FinanceLedger.currentRates();
    final events = <OfferEvent>[];
    List<String>? newOrder;
    final error = await LocalRequestService.transact<String?>((records) {
      final r = _find(records, reference);
      final offer = currentOffer(r);
      if (offer == null || offer['riderId'] != riderId) return 'This offer is no longer available to you.';
      final expiry = expiresAt(offer);
      if (expiry != null && !current.isBefore(expiry)) {
        offer['status'] = 'expired';
        offer['decidedAt'] = current.toIso8601String();
        _history(r, '${offer['riderName']} tried to accept after the 2 minutes ended; offer expired', current);
        _offerNext(r, records, state, current, events);
        return 'Sorry, this offer expired before you accepted it. It has moved to the next rider.';
      }
      final rider = SpectrumRiders.byId(riderId);
      final candidate = rider == null ? null : evaluate(rider, r, records, state);
      if (rider == null || candidate == null) {
        offer['status'] = 'withdrawn';
        offer['reason'] = 'No longer fits the rider\'s route or capacity';
        offer['decidedAt'] = current.toIso8601String();
        _history(r, 'Offer withdrawn from ${offer['riderName']}: no longer fits their route', current);
        _offerNext(r, records, state, current, events);
        return 'This delivery no longer fits your current route or carrying capacity, so it has been offered to another rider.';
      }
      offer['status'] = 'accepted';
      offer['decidedAt'] = current.toIso8601String();
      final d = dispatchOf(r)!;
      d['state'] = assigned;
      d['message'] = '${rider.name} accepted and will reach the pickup in about ${_minutes(candidate.plan.pickupEtaMinutes)} min.';
      r['assignedRiderId'] = rider.id;
      r['assignedRiderName'] = rider.name;
      r['offerDecision'] = 'accepted';
      r['acceptedAt'] = current.toIso8601String();
      r['status'] = _stages[1];
      r['commissionRate'] = rates.riderCommission;
      r['pickupEtaMinutesAtAcceptance'] = (candidate.plan.pickupEtaMinutes * 10).round() / 10;
      _history(r, 'Offer accepted by ${rider.name}', current);
      newOrder = candidate.plan.stops.map((s) => s.key).toList();
      return null;
    });
    final order = newOrder;
    if (order != null) {
      await RiderStateStore.update((s) => RiderStateStore.setRoute(s, riderId, order));
    }
    _emit(events);
    return error;
  }

  static Future<void> reject(String reference, String riderId, String reason, {DateTime? now}) async {
    if (reason.trim().isEmpty) throw ArgumentError('Select a reason for rejecting.');
    final current = now ?? DateTime.now();
    final state = await RiderStateStore.load();
    final events = <OfferEvent>[];
    await LocalRequestService.transact<void>((records) {
      final r = _find(records, reference);
      final offer = currentOffer(r);
      if (offer == null || offer['riderId'] != riderId) throw StateError('This offer is no longer available to you.');
      offer['status'] = 'rejected';
      offer['reason'] = reason.trim();
      offer['decidedAt'] = current.toIso8601String();
      _history(r, '${offer['riderName']} rejected the offer: ${reason.trim()}', current);
      _offerNext(r, records, state, current, events);
    });
    _emit(events);
  }

  /// Customer cancellation: free until the parcel is collected (stage 3).
  static Future<void> cancelByCustomer(String reference, String reason, {DateTime? now}) async {
    final current = now ?? DateTime.now();
    await LocalRequestService.transact<void>((records) {
      final r = _find(records, reference);
      if (r['cancelled'] == true) throw StateError('This delivery is already cancelled.');
      if (r['status'] == _stages.last) throw StateError('This delivery has already been completed.');
      if (stageOf(r) >= 3) {
        throw StateError('The package has already been collected, so this delivery can no longer be cancelled in the app. Please contact SmileYobu Dispatch.');
      }
      final iso = current.toIso8601String();
      final offer = currentOffer(r);
      if (offer != null) {
        offer['status'] = 'withdrawn';
        offer['reason'] = 'Customer cancelled';
        offer['decidedAt'] = iso;
      }
      final d = dispatchOf(r);
      if (d != null) {
        d['state'] = cancelled;
        d['message'] = 'Cancelled by the customer.';
      }
      r['cancelled'] = true;
      r['cancelledAt'] = iso;
      r['cancellationReason'] = reason.trim();
      if (r['assignedRiderId'] != null) {
        r['riderReleased'] = true;
        r['releasedAt'] = iso;
      }
      if (PaymentRules.isPaid(r)) {
        r['refundDueGmd'] = (PaymentRules.payment(r)?['amountGmd'] as num?) ?? PaymentRules.amountDue(r);
      }
      _history(r, 'Cancelled by the customer${reason.trim().isEmpty ? '' : ': ${reason.trim()}'}', current);
    });
  }

  /// Offers the rider accepted out of all offers they answered or let expire.
  static ({int accepted, int total}) acceptanceOf(String riderId, List<Map<String, dynamic>> records) {
    var accepted = 0;
    var total = 0;
    for (final r in records) {
      for (final o in offersOf(r)) {
        if (o['riderId'] != riderId) continue;
        final status = o['status'];
        if (status == 'accepted' || status == 'rejected' || status == 'expired') {
          total++;
          if (status == 'accepted') accepted++;
        }
      }
    }
    return (accepted: accepted, total: total);
  }

  /// Average customer rating (1–5) and number of ratings for a rider.
  static ({double average, int count}) ratingOf(String riderId, List<Map<String, dynamic>> records) {
    var total = 0.0;
    var count = 0;
    for (final r in records) {
      final rating = r['riderRating'];
      if (r['assignedRiderId'] == riderId && rating is num) {
        total += rating.toDouble();
        count++;
      }
    }
    return (average: count == 0 ? 0.0 : total / count, count: count);
  }

  /// Ordered remaining stops for a rider, for display.
  static Future<List<RouteStop>> routeFor(String riderId) async {
    final records = await LocalRequestService.recent();
    final state = await RiderStateStore.load();
    return remainingStops(activeFor(riderId, records), RiderStateStore.routeOrder(state, riderId));
  }
}
