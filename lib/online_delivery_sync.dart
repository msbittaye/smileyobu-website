import 'dart:async';

import 'package:flutter/foundation.dart';

import 'local_request_service.dart';
import 'saved_places.dart';
import 'supabase/delivery_server.dart';
import 'supabase/dispatch_server.dart';
import 'supabase/spectrum_supabase.dart';

/// Pilot: copies the server's status of the customer's online bookings onto
/// the phone copy every 10 seconds, so My deliveries and the in-app
/// notifications show what really happens (rider found, accepted, cancelled).
class OnlineDeliverySync {
  static Timer? _timer;
  static bool _busy = false;

  static void start() {
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => refresh());
    try {
      // Somebody signs in: their deliveries appear straight away.
      SpectrumSupabase.client.auth.onAuthStateChange.listen((_) {
        final user = DeliveryServer.currentUserId;
        if (user != null && _restoredFor != user) restore();
      }, onError: (Object _) {});
    } catch (_) {/* Supabase not configured */}
    refresh();
  }

  // -------------------------------------------------------------------------
  // The list of deliveries belongs to the account, not to the phone: after signing in on another
  // phone, after installing the app again or in the second app of "Dual Messenger", the bookings
  // that are missing on this phone are fetched from the server.

  /// Being fetched now (My deliveries shows a progress bar).
  static final ValueNotifier<bool> restoring = ValueNotifier<bool>(false);
  /// The last attempt failed (no internet).
  static bool restoreFailed = false;
  static String? _restoredFor;
  static DateTime? _restoredAt;
  static Future<void>? _restore;

  static Future<void> restore() => _restore ??= _fetchMissing().whenComplete(() => _restore = null);

  /// Opening My deliveries: look again, but not more than once every 30 seconds.
  static Future<void> restoreIfOld() async {
    final at = _restoredAt;
    if (_restoredFor == DeliveryServer.currentUserId && at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 30)) {
      return;
    }
    await restore();
  }

  static Future<void> _fetchMissing() async {
    final me = DeliveryServer.currentUserId;
    if (me == null) return;
    restoring.value = true;
    try {
      final rows = await DeliveryServer.myDeliveries();
      // Bookings that Dispatch made for customers: also mark the ones already on this phone.
      final channel = {for (final d in rows) if (d['booked_through'] != null) '${d['id']}': '${d['booked_through']}'};
      if (channel.isNotEmpty) {
        await LocalRequestService.transact<bool>((records) {
          var changed = false;
          for (final r in records) {
            final c = channel['${r['serverId']}'];
            if (c != null && r['bookedThrough'] != c) { r['bookedThrough'] = c; changed = true; }
          }
          return changed;
        }, persistIf: (changed) => changed);
      }
      final known = (await LocalRequestService.recent()).map((r) => '${r['serverId']}').toSet();
      final missing = rows.where((d) => !known.contains('${d['id']}')).toList();
      if (missing.isNotEmpty) {
        final name = await DeliveryServer.myName();
        final found = [for (final d in missing) _fromServer(d, rows, me, name)];
        // What is happening now with the ones that are not finished.
        for (final r in found.where(_open).take(20)) {
          try {
            r.addAll(_valuesFrom(await DispatchServer.myDeliveryStatus('${r['serverId']}'), r));
          } catch (_) {/* the next round asks again */}
        }
        if (DeliveryServer.currentUserId != me) return; // somebody else signed in meanwhile
        await LocalRequestService.transact<void>((records) {
          for (final r in found) {
            if (records.any((x) => x['serverId'] == r['serverId'])) continue;
            // Saved online before, but this phone never got the answer.
            final own = records.indexWhere((x) => x['serverId'] == null && x['reference'] == r['reference'] &&
                x['authenticatedUserId'] == me);
            if (own >= 0) {
              records[own].addAll({'serverId': r['serverId'], 'serverSyncedAt': r['serverSyncedAt'], 'serverSyncError': null});
            } else {
              records.add(r);
            }
          }
          _newestFirst(records);
        });
      }
      _restoredFor = me;
      _restoredAt = DateTime.now();
      restoreFailed = false;
    } catch (e) {
      debugPrint('Deliveries could not be fetched: $e');
      restoreFailed = true;
    } finally {
      restoring.value = false;
    }
  }

  static void _newestFirst(List<Map<String, dynamic>> records) {
    DateTime at(Map<String, dynamic> r) => DateTime.tryParse('${r['createdAt'] ?? ''}') ?? DateTime(2000);
    int stop(Map<String, dynamic> r) => (r['tripStop'] as num?)?.toInt() ?? 1;
    records.sort((a, b) {
      final byTime = at(b).compareTo(at(a));
      return byTime != 0 ? byTime : stop(a).compareTo(stop(b));
    });
  }

  /// A booking from the server in the shape this phone keeps.
  static Map<String, dynamic> _fromServer(Map<String, dynamic> d, List<Map<String, dynamic>> all, String me, String myName) {
    String? local(Object? iso) => DateTime.tryParse('${iso ?? ''}')?.toLocal().toIso8601String();
    double? number(Object? v) => (v as num?)?.toDouble();
    List<String> phones(Object? v) => v is List ? v.map((e) => '$e').toList() : const [];
    bool mine(Object? name) => myName.isNotEmpty && '${name ?? ''}'.trim().toLowerCase() == myName.toLowerCase();
    final status = '${d['status']}';
    final trip = d['trip_id'] == null ? const <Map<String, dynamic>>[]
        : all.where((x) => x['trip_id'] == d['trip_id']).toList();
    final lead = trip.where((x) => x['trip_stop'] == 1).toList();
    // The whole price of a trip is on drop-off 1.
    final fee = d['trip_id'] != null && d['trip_stop'] != 1 ? 0.0 : number(d['estimated_fee_gmd']) ?? 0.0;
    final finished = const ['delivered', 'returned', 'cancelled'].contains(status);
    return {
      'reference': '${d['reference']}', 'serverId': d['id'], 'serverSyncedAt': DateTime.now().toIso8601String(),
      'restored': true, 'authenticatedUserId': me, 'customerAccessMode': 'Authenticated account',
      'createdAt': local(d['submitted_at']) ?? DateTime.now().toIso8601String(),
      if (d['booked_through'] != null) 'bookedThrough': d['booked_through'],
      if (d['food_gmd'] != null) 'foodGmd': d['food_gmd'],
      'status': status == 'delivered' || status == 'returned' ? LocalRequestService.stages.last : LocalRequestService.stages.first,
      if (d['trip_id'] != null) ...{
        'tripId': d['trip_id'], 'tripStop': d['trip_stop'], 'tripCount': trip.length,
        'tripTotalGmd': number((lead.isEmpty ? d : lead.first)['estimated_fee_gmd']), 'tripLegFeeGmd': number(d['trip_leg_fee_gmd']),
      },
      'pickup': d['pickup_label'], 'destination': d['destination_label'],
      'pickupLandmarks': d['pickup_landmarks'] ?? '', 'destinationLandmarks': d['destination_landmarks'] ?? '',
      'pickupLat': number(d['pickup_lat']), 'pickupLng': number(d['pickup_lng']),
      'dropLat': number(d['destination_lat']), 'dropLng': number(d['destination_lng']),
      'senderName': d['sender_name'], 'recipientName': d['recipient_name'],
      'senderChoice': mine(d['sender_name']) ? 'Myself' : 'Someone else',
      'recipientChoice': mine(d['recipient_name']) ? 'Myself' : 'Someone else',
      'senderPhones': phones(d['sender_phones']), 'recipientPhones': phones(d['recipient_phones']),
      if (d['goods_payment'] != null) ...{'bring': true, 'goodsPayment': d['goods_payment'], 'goodsAmountGmd': d['goods_amount_gmd']},
      'size': d['parcel_size'] ?? '', 'fragile': d['fragile'] == true ? 'Yes' : 'No',
      'noProhibitedItemsConfirmed': d['no_prohibited_items_confirmed'] == true,
      'parcelCategory': '', 'parcelDescription': '',
      'estimatedKm': number(d['estimated_km']), 'estimatedGmd': fee, 'provisional': false,
      'paymentTimingPreference': d['payment_timing_preference'], 'paymentMethodPreference': d['payment_method_preference'],
      'payment': {'status': d['payment_status'] == 'paid' ? 'paid' : 'awaiting', 'amountDueGmd': fee},
      'scheduledFor': local(d['scheduled_for']),
      'serverStatus': status, 'serverSearchState': status, 'serverPaymentStatus': d['payment_status'],
      if (finished) 'serverPhase': status, // nothing more to ask
      if (status == 'delivered') 'completedAt': local(d['delivered_at']),
      if (status == 'returned') ...{'completedAt': local(d['returned_at']), 'outcome': 'returned'},
      if (status == 'cancelled') ...{'cancelled': true, 'cancelledAt': local(d['cancelled_at']), 'cancellationReason': d['cancel_note']},
      if (d['customer_rating'] != null) ...{'riderRating': d['customer_rating'], 'ratingComment': d['rating_comment'] ?? '',
        'ratedAt': local(d['rated_at'])},
    };
  }

  /// What the server says about a booking, in the fields of the phone copy.
  static Map<String, dynamic> _valuesFrom(Map<String, dynamic> s, Map<String, dynamic> r) {
    if (s.isEmpty) return const {};
    final values = <String, dynamic>{
      'serverStatus': s['status'],
      'serverSearchState': s['search_state'],
      'serverRiderName': s['rider_name'],
      'serverPaymentStatus': s['payment_status'],
      // This stop: next, on_the_way, delivered, not_available, returning, handed_back, returned…
      'serverPhase': s['parcel'] is Map ? (s['parcel'] as Map)['phase'] : null,
    };
    if (s['payment_status'] == 'paid' && r['payment'] is Map) {
      values['payment'] = {...Map<String, dynamic>.from(r['payment'] as Map), 'status': 'paid'};
    }
    if (s['status'] == 'delivered') {
      values['status'] = LocalRequestService.stages.last;
      values['completedAt'] = '${s['delivered_at'] ?? DateTime.now().toIso8601String()}';
    }
    if (s['status'] == 'returned') {
      values['status'] = LocalRequestService.stages.last; // finished …
      values['outcome'] = 'returned'; // … but never "Delivered"
      values['completedAt'] = '${s['returned_at'] ?? DateTime.now().toIso8601String()}';
    }
    if (s['status'] == 'cancelled') {
      values['cancelled'] = true;
      values['cancelledAt'] = DateTime.now().toIso8601String();
      values['cancellationReason'] = s['cancel_note'] ?? 'Cancelled by SmileYobu';
    }
    return values;
  }

  /// A booking saved online whose rider search runs on the server.
  static bool isOnline(Map<String, dynamic> r) =>
      r['serverId'] != null && r['dispatch'] == null;

  static bool _open(Map<String, dynamic> r) =>
      r['cancelled'] != true &&
      r['status'] != LocalRequestService.stages.last &&
      !const ['delivered', 'cancelled', 'returned'].contains('${r['serverStatus']}');

  /// Finished before the app knew "Returned": asked once more, because returned parcels were shown as delivered.
  static bool _toCorrect(Map<String, dynamic> r) =>
      r['serverPhase'] == null && r['cancelled'] != true && r['serverStatus'] == 'delivered';

  static Future<void> refresh() async {
    if (_busy || !DeliveryServer.signedIn) return;
    _busy = true;
    try {
      if (_restoredFor != DeliveryServer.currentUserId) await restore();
      unawaited(SavedPlacesStore.load()); // sends saved places that are still waiting for internet
      final records = (await LocalRequestService.recent())
          .where(DeliveryServer.isMine)
          .where((r) => isOnline(r) && (_open(r) || _toCorrect(r)))
          .take(20) // a trip has one record per drop-off
          .toList();
      if (records.isEmpty) return;
      final all = await DispatchServer.myDeliveriesNow([for (final r in records) '${r['serverId']}']);
      for (final r in records) {
        try {
          final s = all != null ? all['${r['serverId']}'] ?? const <String, dynamic>{}
              : await DispatchServer.myDeliveryStatus('${r['serverId']}');
          if (s.isEmpty) continue;
          final values = _valuesFrom(s, r);
          final changed = const ['serverStatus', 'serverSearchState', 'serverRiderName', 'serverPaymentStatus', 'serverPhase']
              .any((k) => '${r[k]}' != '${values[k]}');
          if (!changed) continue;
          final rider = '${s['rider_name'] ?? ''}'.trim();
          final history = switch ('${s['search_state']}') {
            'assigned' => rider.isEmpty ? 'A rider accepted (online)' : '$rider accepted (online)',
            'heading_to_pickup' => 'Rider heading to pickup (online)',
            'collected' => 'Package collected (online)',
            'on_the_way' => 'On the way to the receiver (online)',
            'delivered' => 'Delivered (online)',
            'not_available' => 'Receiver not available (online)',
            'returned' => 'Returned to the sender (online)',
            'awaiting_payment' => 'Waiting for the payment (online)',
            'awaiting_restaurant' => 'Waiting for the restaurant (online)',
            'cooking' => 'The food is being cooked (online)',
            'no_rider' => 'No rider available yet (online)',
            'cancelled' => 'Cancelled (online)',
            _ => null,
          };
          await LocalRequestService.setFields('${r['reference']}', values, history: history);
        } catch (_) {
          // No connection or not installed yet: try again on the next round.
        }
      }
    } catch (_) {
      // No connection, or the server is slow: try again on the next round.
    } finally {
      _busy = false;
    }
  }
}
