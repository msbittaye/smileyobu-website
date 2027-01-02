import 'package:flutter/foundation.dart';

import '../local_request_service.dart';
import 'spectrum_supabase.dart';

/// Pilot step 1: bookings are saved to Supabase as well as on the phone.
/// The phone copy still drives the preview screens; the online copy is what
/// Dispatch sees from other phones.
class DeliveryServer {
  static bool get signedIn {
    try {
      return SpectrumSupabase.client.auth.currentUser != null;
    } catch (_) {
      return false; // Supabase not configured (e.g. run without the keys file).
    }
  }

  static String? get currentUserId {
    try {
      return SpectrumSupabase.client.auth.currentUser?.id;
    } catch (_) {
      return null;
    }
  }

  /// Bookings made by the signed-in account (guest bookings when signed out).
  /// The preview keeps all bookings on the phone, shared by every account.
  static bool isMine(Map<String, dynamic> r) {
    final me = currentUserId;
    return me == null ? r['authenticatedUserId'] == null : r['authenticatedUserId'] == me;
  }

  /// Booked by Dispatch for a customer who wrote or called. Never shown among the person's own deliveries.
  static bool isDesk(Map<String, dynamic> r) => '${r['bookedThrough'] ?? ''}'.isNotEmpty;

  /// The own deliveries of this account.
  static bool isPersonal(Map<String, dynamic> r) => isMine(r) && !isDesk(r);

  /// A booking for a customer is being made: no private places on the screen.
  static bool deskOpen = false;

  static List<String> _list(Object? value) =>
      value is List ? value.map((e) => '$e').where((e) => e.trim().isNotEmpty).toList() : const [];

  /// The phone's own time, sent with its time zone (matters when the phone is not in The Gambia).
  static String? utc(Object? iso) => DateTime.tryParse('${iso ?? ''}')?.toUtc().toIso8601String();

  /// The booking in the shape the server function expects.
  static Map<String, dynamic> payloadFor(Map<String, dynamic> r) => {
    'reference': r['reference'],
    'sender_name': r['senderName'],
    'recipient_name': r['recipientName'],
    'sender_phones': _list(r['senderPhones']),
    'recipient_phones': _list(r['recipientPhones']),
    'pickup_label': r['pickup'],
    'pickup_lat': r['pickupLat'],
    'pickup_lng': r['pickupLng'],
    'pickup_landmarks': r['pickupLandmarks'],
    'destination_label': r['destination'],
    'destination_lat': r['dropLat'],
    'destination_lng': r['dropLng'],
    'destination_landmarks': r['destinationLandmarks'],
    'parcel_size': r['size'],
    'fragile': r['fragile'] == 'Yes',
    'no_prohibited_items': r['noProhibitedItemsConfirmed'] == true,
    'estimated_km': r['estimatedKm'],
    'fee_gmd': r['estimatedGmd'],
    'tip_gmd': 0,
    'payment_timing': r['paymentTimingPreference'],
    'payment_method': r['paymentMethodPreference'],
    'scheduled_for': utc(r['scheduledFor']),
    // "Bring it to me": the rider pays the shop (SQL 72).
    if (r['goodsPayment'] != null) ...{'goods_payment': r['goodsPayment'], 'goods_amount_gmd': r['goodsAmountGmd']},
  };

  /// Codes the server replaced (old code → server code), so screens can show the right one.
  static final Map<String, String> renamed = {};

  /// Sends a saved booking to the server and records the outcome on the phone
  /// copy. Never throws: a failure is shown in My deliveries with a Retry.
  static Future<bool> sync(String reference) async {
    if (!signedIn) return false;
    final r = await LocalRequestService.byReference(reference);
    if (r == null || r['serverId'] != null) return r?['serverId'] != null;
    try {
      final result = await SpectrumSupabase.client.rpc('create_delivery', params: {'p': payloadFor(r)});
      final map = result is Map ? Map<String, dynamic>.from(result) : const <String, dynamic>{};
      // The server may have given a different code (if this one was taken): use the server's.
      var serverReference = '${map['reference'] ?? ''}';
      if (serverReference.isEmpty && map['id'] != null) {
        try {
          final row = await SpectrumSupabase.client.from('deliveries').select('reference').eq('id', map['id']).maybeSingle();
          serverReference = '${row?['reference'] ?? ''}';
        } catch (_) {}
      }
      await LocalRequestService.setFields(reference, {
        'serverId': map['id'],
        'serverSyncedAt': DateTime.now().toIso8601String(),
        'serverSyncError': null,
        if (serverReference.isNotEmpty && serverReference != reference) 'reference': serverReference,
      }, history: 'Saved online');
      if (serverReference.isNotEmpty && serverReference != reference) renamed[reference] = serverReference;
      // Booked by Dispatch for a customer (SQL 070). Without the mark the booking is still right.
      if (isDesk(r) && map['id'] != null) await markDesk('${map['id']}', '${r['bookedThrough']}');
      // Fetched from the server at the same moment: keep only the phone's own copy.
      await LocalRequestService.transact<bool>((records) {
        final before = records.length;
        records.removeWhere((x) => x['serverId'] == map['id'] && x['restored'] == true);
        return records.length != before;
      }, persistIf: (changed) => changed);
      return true;
    } catch (e) {
      debugPrint('Online save failed for $reference: $e');
      await LocalRequestService.setFields(reference, {'serverSyncError': _friendly(e)});
      return false;
    }
  }

  static Future<void> markDesk(String deliveryId, String channel) async {
    try {
      await SpectrumSupabase.client.rpc('dispatch_booked_for_customer', params: {'p_delivery': deliveryId, 'p_channel': channel});
    } catch (e) {
      debugPrint('Channel not saved: $e');
    }
  }

  /// All bookings of the signed-in customer, newest first (at most 200).
  static Future<List<Map<String, dynamic>>> myDeliveries() async {
    final rows = await SpectrumSupabase.client.rpc('my_deliveries').timeout(const Duration(seconds: 20));
    return rows is List ? rows.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
  }

  /// Full name of the signed-in customer ('' when it cannot be read).
  static Future<String> myName() async {
    try {
      final row = await SpectrumSupabase.client.from('profiles').select('full_name').eq('id', currentUserId ?? '').maybeSingle();
      return '${row?['full_name'] ?? ''}'.trim();
    } catch (_) {
      return '';
    }
  }

  static String _friendly(Object e) {
    final text = '$e';
    if (text.contains('SocketException') || text.contains('Failed host lookup')) return 'No internet connection';
    if (text.contains('create_delivery') && text.contains('not find')) {
      return 'Something is not ready on our side. Please try again later or contact SmileYobu.';
    }
    final match = RegExp(r'message: ([^,]+)').firstMatch(text);
    return match?.group(1) ?? 'Could not save online';
  }

  /// Every booking on the server (Dispatch accounts only).
  static Future<List<Map<String, dynamic>>> dispatchDeliveries() async {
    final rows = await SpectrumSupabase.client.rpc('dispatch_deliveries');
    return rows is List ? rows.map((e) => Map<String, dynamic>.from(e as Map)).toList() : const [];
  }
}
